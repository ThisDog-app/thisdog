<?php
declare(strict_types=1);

/**
 * Das Rudel: wer zu einem Hund gehört, und wie man dazukommt.
 *
 *   GET  ?action=list                         → meine Rudel mit Mitgliedern; `upcoming`: Betreuungen, die erst beginnen
 *   POST ?action=peek     {invite}            → Vorschau einer Einladung (auch ohne Anmeldung), tritt nicht bei
 *   POST ?action=invite   {pack, role?, from?, until?, lookup?, sealedKey?} → Einladungslink (1 Tag, für mehrere),
 *                                             role: owner|sitter; from/until („JJJJ-MM-TT“): Betreuungszeitraum für
 *                                             Hundesitter; lookup/sealedKey: kurzer Link (die App hängt „#<Geheimnis>“ an)
 *   POST ?action=access   {pack, member, from, until} → Betreuungszeitraum von Hundesitter:innen ändern (nur Besitzer:innen; null = unbefristet)
 *   POST ?action=scope    {pack, scope}       → was Hundesitter:innen sehen: all | limited (nur Besitzer:innen)
 *   POST ?action=role     {pack, member, role}  → Rolle ändern (nur Besitzer:innen)
 *   POST ?action=notify   {pack, member, allowed?, wanted?} → Mitteilungen (allowed: Besitzer:innen, wanted: man selbst)
 *   POST ?action=join     {invite}            → mit einer Einladung beitreten → {pack, already, role, startsOn?}
 *   POST ?action=leave    {pack, transferTo?} → Rudel verlassen; transferTo: dieses Mitglied wird vorher Besitzer:in
 *   POST ?action=remove   {pack, member}      → ein Mitglied entfernen (nur Besitzer:innen, nicht sich selbst)
 *   POST ?action=revoke_invites {pack}        → alle offenen Einladungslinks ungültig machen (nur Besitzer:innen)
 *   POST ?action=name     {pack, name}        → wie ich im Rudel heiße („Anna“)
 *   POST ?action=create                       → ein weiteres Rudel (zweiter Hund)
 *   POST ?action=seal     {pack}              → {granted}: dieses Gerät legt den Schlüssel an (nur Besitzer:innen)
 *
 * Besitzer:innen laden ein, vergeben Rollen und können Mitglieder entfernen; Hundesitter:innen sind dabei, ohne gestört zu werden.
 */

require_once __DIR__ . '/lib.php';
require_once __DIR__ . '/lib-db.php';
require_once __DIR__ . '/lib-pack.php';
require_once __DIR__ . '/auth-session.php';

handle_preflight();
guard_origin();

try {
	$pdo = db();
	$session = current_session($pdo);
	$action = (string) ($_GET['action'] ?? '');
	if ($action !== 'list' && ($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') respond(['error' => 'method_not_allowed'], 405);
	$body = pack_json_input();

	// Vorschau vor dem Beitreten: Wer den Link hat, darf sehen, wozu er einlädt – auch vor dem Anlegen eines Kontos.
	if ($action === 'peek') {
		$secret = str_in($body, 'invite');
		if (!preg_match('/^[A-Za-z0-9_-]{20,64}$/', $secret)) respond(['error' => 'invite_unknown'], 404);
		if (!rate_ok('peek', 30)) respond(['error' => 'rate_limited'], 429);
		$r = peek_invite($pdo, $secret, $session === null ? null : (int) $session['account_id']);
		if (isset($r['error'])) respond($r, $r['error'] === 'invite_unknown' ? 404 : 410);
		respond($r);
	}

	if ($session === null) respond(['error' => 'not_signed_in'], 401);
	$accountId = (int) $session['account_id'];
	$member = function () use ($pdo, $accountId, $body): int {
		$packId = resolve_pack($pdo, $accountId, isset($body['pack']) ? (int) $body['pack'] : null);
		if ($packId === null) respond(['error' => 'not_a_member'], 403);
		return $packId;
	};

	switch ($action) {
		case 'list':
			// Legt das erste Rudel an, falls es fehlt – nicht für jemanden, der nur auf den Beginn einer Betreuung wartet.
			if (!account_packs($pdo, $accountId) && !account_upcoming($pdo, $accountId)) create_pack($pdo, $accountId);
			respond(['me' => $accountId, 'packs' => array_map(
				fn($id) => ['id' => $id, 'members' => pack_members($pdo, $id, is_owner($pdo, $id, $accountId)), 'sealed' => pack_sealed($pdo, $id),
					'openInvites' => open_invites($pdo, $id), 'sitterScope' => pack_scope($pdo, $id), 'ownerless' => pack_ownerless($pdo, $id)],
				account_packs($pdo, $accountId),
			), 'upcoming' => account_upcoming($pdo, $accountId)]);

		case 'invite':
			$packId = $member();
			if (!is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner'], 403);
			if (!rate_ok('invite:' . $accountId, 20)) respond(['error' => 'rate_limited'], 429);
			// Ohne Angabe als Hundesitter:in: Ein weitergeleiteter Link soll nicht zur Besitzer:in machen.
			$role = str_in($body, 'role', 'sitter');
			if (!in_array($role, PACK_ROLES, true)) respond(['error' => 'bad_role'], 400);
			$from = clean_day($body['from'] ?? null);
			$until = clean_day($body['until'] ?? null);
			if ($from !== null && $until !== null && $until < $from) respond(['error' => 'bad_range'], 400);
			$short = short_invite($body);
			$invite = create_invite($pdo, $packId, $accountId, $role, $from, $until, $short);
			respond([
				// Kurzer Link: nur der Pfad – das Geheimnis kennt allein die App und hängt es hinter „#“ an.
				'url' => rtrim((string) cfg('APP_URL', 'https://thisdog.app'), '/') . '/rudel/' . ($short === null ? $invite['secret'] : ''),
				'expiresAt' => $invite['expiresAt'],
			]);

		case 'join':
			$secret = str_in($body, 'invite');
			if (!preg_match('/^[A-Za-z0-9_-]{20,64}$/', $secret)) respond(['error' => 'invite_unknown'], 404);
			if (!rate_ok('join:' . $accountId, 30)) respond(['error' => 'rate_limited'], 429);
			$result = join_with_invite($pdo, $accountId, $secret);
			if (isset($result['error'])) respond($result, $result['error'] === 'invite_unknown' ? 404 : 410);
			respond($result + ['members' => pack_members($pdo, $result['pack'], false)]);

		case 'leave':
			// Auch wer erst später betreut, darf vorher gehen.
			$packId = isset($body['pack']) && member_role($pdo, (int) $body['pack'], $accountId) !== null ? (int) $body['pack'] : $member();
			$to = isset($body['transferTo']) && $body['transferTo'] !== null ? (int) $body['transferTo'] : null;
			if ($to !== null && !is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner'], 403);
			$r = leave_pack($pdo, $accountId, $packId, $to);
			if (isset($r['error'])) respond($r, 403);
			respond($r);

		case 'remove':
			$packId = $member();
			$r = remove_member($pdo, $packId, $accountId, (int) ($body['member'] ?? 0));
			if (isset($r['error'])) respond($r, 403);
			respond(['ok' => true, 'members' => pack_members($pdo, $packId)]);

		case 'revoke_invites':
			$packId = $member();
			if (!is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner'], 403);
			respond(['ok' => true, 'revoked' => revoke_invites($pdo, $packId)]);

		case 'name':
			$packId = $member();
			if (isset($body['name']) && !is_string($body['name'])) respond(['error' => 'bad_name'], 422);
			set_display_name($pdo, $accountId, $packId, str_in($body, 'name'));
			respond(['ok' => true, 'members' => pack_members($pdo, $packId, is_owner($pdo, $packId, $accountId))]);

		case 'role':
			$packId = $member();
			$r = set_member_role($pdo, $packId, $accountId, (int) ($body['member'] ?? 0), str_in($body, 'role'));
			if (isset($r['error'])) respond($r, 403);
			respond(['ok' => true, 'members' => pack_members($pdo, $packId)]);

		case 'access':
			$packId = $member();
			$r = set_member_access($pdo, $packId, $accountId, (int) ($body['member'] ?? 0), clean_day($body['from'] ?? null), clean_day($body['until'] ?? null));
			// Ein neuer Zeitraum kann den Zugang schon jetzt beenden; die Antwort zeigt dann das Rudel ohne ihn.
			if (!isset($r['error'])) account_packs($pdo, (int) ($body['member'] ?? 0));
			if (isset($r['error'])) respond($r, $r['error'] === 'bad_range' ? 400 : 403);
			respond(['ok' => true, 'members' => pack_members($pdo, $packId)]);

		case 'scope':
			$packId = $member();
			if (!is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner'], 403);
			$scope = str_in($body, 'scope');
			if (!in_array($scope, SITTER_SCOPES, true)) respond(['error' => 'bad_scope'], 400);
			$was = pack_scope($pdo, $packId);
			$pdo->prepare('UPDATE packs SET sitter_scope = ? WHERE id = ?')->execute([$scope, $packId]);
			// Freigeben: Was Hundesitter bisher nicht bekamen, bekommt eine neue Revision – sonst käme es auf ihren Geräten
			// nie an, denn die holen ab ihrer Revision, und die ist längst darüber hinweg (L02).
			if ($was === 'limited' && $scope === 'all') pack_rerev_kinds($pdo, $packId, SITTER_PRIVATE_KINDS);
			respond(['ok' => true, 'sitterScope' => $scope]);

		case 'notify':
			$packId = $member();
			$list = fn($k) => isset($body[$k]) && is_array($body[$k]) ? array_values(array_filter($body[$k], 'is_string')) : null;
			$r = set_member_notify($pdo, $packId, $accountId, (int) ($body['member'] ?? $accountId), $list('allowed'), $list('wanted'));
			if (isset($r['error'])) respond($r, 403);
			respond(['ok' => true, 'members' => pack_members($pdo, $packId, is_owner($pdo, $packId, $accountId))]);

		case 'seal':
			// Ein Rudel wird einmal verschlüsselt. Den Schlüssel legt das erste Gerät an,
			// das fragt; andere warten, bis er sie über den iCloud-Schlüsselbund oder einen
			// Einladungslink erreicht. Liegt noch nichts Verschlüsseltes vor (das Gerät
			// stürzte nach dem Fragen ab), darf erneut angelegt werden.
			// In einem Schritt: Zwei Geräte, die zugleich fragen, bekämen sonst beide ja und legten zwei Schlüssel an.
			// Liegt noch nichts Verschlüsseltes vor, darf dasselbe Konto sofort erneut anlegen (Absturz nach dem Fragen),
			// ein anderes erst nach zehn Minuten.
			$packId = $member();
			// Versiegeln entscheidet über alle Daten des Rudels (danach verschwindet der Klartext vom Server) – das tun
			// Besitzer:innen, nicht Hundesitter:innen mit einem Schlüssel, den nur sie hätten (SRV-08).
			if (!is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner', 'granted' => false], 403);
			$now = time();
			$granted = false;
			if (!pack_has_sealed_records($pdo, $packId)) {
				$grant = $pdo->prepare('UPDATE packs SET sealed_at = ?, sealed_by = ? WHERE id = ? AND (sealed_at IS NULL OR sealed_by = ? OR sealed_at < ?)');
				$grant->execute([$now, $accountId, $packId, $accountId, $now - 600]);
				$granted = $grant->rowCount() === 1;
			}
			respond(['granted' => $granted]);

		case 'create':
			// Ein eigenes Rudel für einen Hund, der noch keins hat (etwa neben einem Hund als Hundesitter).
			if (!rate_ok('create:' . $accountId, 10)) respond(['error' => 'rate_limited'], 429);
			$packId = create_pack($pdo, $accountId);
			respond(['pack' => $packId, 'members' => pack_members($pdo, $packId)]);
	}
	respond(['error' => 'unknown_action'], 404);
} catch (Throwable $e) {
	error_log('[stella] Rudel: ' . $e->getMessage());
	respond(['error' => 'server_error'], 500);
}

function pack_json_input(): array
{
	$raw = file_get_contents('php://input');
	$data = is_string($raw) && $raw !== '' ? json_decode($raw, true) : null;
	return is_array($data) ? $data : [];
}
