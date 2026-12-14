<?php
declare(strict_types=1);

/**
 * Das Rudel: die Menschen eines Hundes und ihre gemeinsamen Daten.
 *
 * Ein Konto kann in mehreren Rudeln sein (zwei Hunde, oder der Hund der
 * Eltern). Jedes Konto hat mindestens eines: Wer sich zum ersten Mal anmeldet,
 * bekommt sein eigenes. Wer keines nennt, meint das, dem er zuerst beigetreten
 * ist – so arbeitet die Web-App ohne Änderung weiter.
 */

require_once __DIR__ . '/lib-db.php';

/**
 * Gültigkeit einer Einladung: ein Tag. Ein Link reicht weiter für mehrere (beide Hundesitter), aber ein weitergeleiteter
 * oder in einem Chat liegengebliebener Link öffnet am nächsten Tag nichts mehr.
 */
const INVITE_TTL = 86400;
/** So früh vor dem ersten Tag einer Betreuung gibt es schon Zugang: Übergabe am Vorabend. */
const ACCESS_EARLY = 12 * 3600;
const PACK_MAX_MEMBERS = 12;

/** Rollen: Besitzer:innen verwalten das Rudel, Hundesitter:innen sind dabei, ohne gestört zu werden. */
const PACK_ROLES = ['owner', 'sitter'];

/**
 * Wofür es sichtbare Mitteilungen gibt:
 *   termine     – ein Termin wurde eingetragen, geändert, gelöscht
 *   gesundheit  – Impfung, Entwurmung, Medikament, Gewicht
 *   tagebuch    – neuer Eintrag im Gesundheitstagebuch
 *   notfall     – der Notfallpass wurde aufgerufen, der Hund ist entlaufen
 *   alltag      – eine Runde, Füttern oder eine Medikamenten-Gabe
 *   bericht     – ein Bericht (meist vom Hundesitter), mit Text oder Foto
 */
const NOTIFY_KINDS = ['termine', 'gesundheit', 'tagebuch', 'notfall', 'alltag', 'bericht'];

/** Was Hundesitter bei „nur das Nötige“ weder bekommen noch schreiben: alles, was zur Krankengeschichte gehört. */
const SITTER_PRIVATE_KINDS = ['notes', 'weight', 'vaccinations', 'deworming', 'doc', 'heat'];
const SITTER_SCOPES = ['all', 'limited'];

/** Was dieses Konto in diesem Rudel nicht sehen darf (Arten). Besitzer:innen und „alles“: nichts. */
function hidden_kinds(PDO $pdo, int $packId, int $accountId): array
{
	if (member_role($pdo, $packId, $accountId) !== 'sitter') return [];
	$s = $pdo->prepare('SELECT sitter_scope FROM packs WHERE id = ?');
	$s->execute([$packId]);
	return $s->fetchColumn() === 'limited' ? SITTER_PRIVATE_KINDS : [];
}

function pack_scope(PDO $pdo, int $packId): string
{
	$s = $pdo->prepare('SELECT sitter_scope FROM packs WHERE id = ?');
	$s->execute([$packId]);
	return (string) ($s->fetchColumn() ?: 'all');
}

/**
 * Kurze Einladungslinks: Die App schickt statt eines Geheimnisses nur die daraus abgeleitete Kennung (`lookup`,
 * 43 Zeichen) und den Schlüssel, verschlüsselt mit einem zweiten daraus abgeleiteten Schlüssel (`sealedKey`). Das
 * Geheimnis selbst steht nur im Link hinter dem „#“ – der Server kann den Schlüssel also nicht öffnen.
 * Gibt [lookup, sealedKey] zurück oder null, wenn die App das alte Verfahren benutzt.
 */
function short_invite(array $body): ?array
{
	$lookup = str_in($body, 'lookup');
	$sealed = str_in($body, 'sealedKey');
	if (!preg_match('/^[A-Za-z0-9_-]{43}$/', $lookup) || !preg_match('/^[A-Za-z0-9_-]{40,200}$/', $sealed)) return null;
	return [$lookup, $sealed];
}

/** „JJJJ-MM-TT“ oder null; alles andere gilt als nicht angegeben. */
function clean_day(mixed $v): ?string
{
	return is_string($v) && preg_match('/^\d{4}-\d{2}-\d{2}$/', $v) && checkdate((int) substr($v, 5, 2), (int) substr($v, 8, 2), (int) substr($v, 0, 4)) ? $v : null;
}

/** Ein Betreuungszeitraum endet am Ende seines letzten Tages, mit zwölf Stunden Kulanz für die Rückgabe. */
function access_over(?string $until, ?int $now = null): bool
{
	if ($until === null) return false;
	$end = strtotime($until . ' 23:59:59');
	return $end !== false && ($now ?? time()) > $end + 12 * 3600;
}

/**
 * Hat die Betreuung schon begonnen? Ab 12 Uhr am Vortag des ersten Tages (Übergabe am Vorabend). Vorher ist ein Hundesitter
 * Mitglied, sieht aber nichts und bekommt keine Mitteilungen – sonst läse er ab dem Beitritt alles mit (SRV-04).
 */
function access_started(?string $from, ?int $now = null): bool
{
	if ($from === null) return true;
	$start = strtotime($from . ' 00:00:00');
	return $start === false || ($now ?? time()) >= $start - ACCESS_EARLY;
}

/**
 * Wie es um die Mitgliedschaft steht: null (kein Mitglied), 'pending' (Betreuung beginnt später), 'over' (vorbei,
 * wird beim nächsten Zugriff ausgetragen) oder 'active'.
 */
function member_state(PDO $pdo, int $packId, int $accountId): ?array
{
	$s = $pdo->prepare('SELECT role, access_from, access_until FROM pack_members WHERE pack_id = ? AND account_id = ?');
	$s->execute([$packId, $accountId]);
	$r = $s->fetch();
	if ($r === false) return null;
	$sitter = $r['role'] === 'sitter';
	$state = !$sitter ? 'active'
		: (access_over($r['access_until']) ? 'over' : (access_started($r['access_from']) ? 'active' : 'pending'));
	return ['state' => $state, 'role' => (string) $r['role'], 'from' => $r['access_from'], 'until' => $r['access_until']];
}

/** Betreuungszeitraum von Hundesitter:innen ändern (nur Besitzer:innen). null heißt unbefristet. */
function set_member_access(PDO $pdo, int $packId, int $byAccount, int $member, ?string $from, ?string $until): array
{
	if (!is_owner($pdo, $packId, $byAccount)) return ['error' => 'not_owner'];
	$role = member_role($pdo, $packId, $member);
	if ($role === null) return ['error' => 'not_a_member'];
	// Nur Hundesitter:innen haben einen Zeitraum. Ein Ende in der Vergangenheit für Besitzer:innen (oder sich selbst) warf
	// das Konto beim nächsten Zugriff hinaus – als letztes Mitglied samt aller Daten des Rudels (L04).
	if ($role !== 'sitter') return ['error' => 'not_sitter'];
	if ($from !== null && $until !== null && $until < $from) return ['error' => 'bad_range'];
	$pdo->prepare('UPDATE pack_members SET access_from = ?, access_until = ? WHERE pack_id = ? AND account_id = ?')
		->execute([$from, $until, $packId, $member]);
	return ['ok' => true];
}

/** Ohne eigene Einstellung: Besitzer:innen dürfen und wollen alles, Hundesitter:innen dürfen alles, wollen aber nichts. */
function notify_defaults(string $role): array
{
	return ['allowed' => NOTIFY_KINDS, 'wanted' => $role === 'owner' ? NOTIFY_KINDS : []];
}

/** Eine gespeicherte Liste (JSON) oder der Standard; nur bekannte Arten. */
function notify_list(?string $json, array $fallback): array
{
	if ($json === null) return $fallback;
	$list = json_decode($json, true);
	return is_array($list) ? array_values(array_intersect(NOTIFY_KINDS, $list)) : $fallback;
}

/**
 * Wer bei welcher Art eine sichtbare Mitteilung bekommt: erlaubt und gewollt. [Konto => [Arten]]
 * Hundesitter außerhalb ihres Zeitraums (noch nicht begonnen, schon vorbei) fehlen ganz – sie bekommen nichts, auch kein
 * „wird vermisst, zuletzt gesehen …“ (SRV-09).
 */
function pack_notify_map(PDO $pdo, int $packId): array
{
	$s = $pdo->prepare('SELECT account_id, role, notify_allowed, notify_wanted, access_from, access_until FROM pack_members WHERE pack_id = ?');
	$s->execute([$packId]);
	$out = [];
	foreach ($s->fetchAll() as $r) {
		if ($r['role'] === 'sitter' && (access_over($r['access_until']) || !access_started($r['access_from']))) continue;
		$d = notify_defaults((string) $r['role']);
		$out[(int) $r['account_id']] = array_values(array_intersect(
			notify_list($r['notify_allowed'], $d['allowed']), notify_list($r['notify_wanted'], $d['wanted'])));
	}
	return $out;
}

function member_role(PDO $pdo, int $packId, int $accountId): ?string
{
	$s = $pdo->prepare('SELECT role FROM pack_members WHERE pack_id = ? AND account_id = ?');
	$s->execute([$packId, $accountId]);
	$r = $s->fetchColumn();
	return $r === false ? null : (string) $r;
}

function is_owner(PDO $pdo, int $packId, int $accountId): bool
{
	return member_role($pdo, $packId, $accountId) === 'owner';
}

/**
 * Rolle ändern (nur Besitzer:innen). Die letzte Person mit der Rolle Besitzer:in wird nicht zur Hundesitter:in:
 * Sonst könnte niemand mehr einladen oder Rollen vergeben.
 */
function set_member_role(PDO $pdo, int $packId, int $byAccount, int $member, string $role): array
{
	if (!in_array($role, PACK_ROLES, true)) return ['error' => 'bad_role'];
	if (!is_owner($pdo, $packId, $byAccount)) return ['error' => 'not_owner'];
	if (member_role($pdo, $packId, $member) === null) return ['error' => 'not_a_member'];
	if ($role === 'sitter') {
		$s = $pdo->prepare("SELECT COUNT(*) FROM pack_members WHERE pack_id = ? AND role = 'owner' AND account_id != ?");
		$s->execute([$packId, $member]);
		if ((int) $s->fetchColumn() === 0) return ['error' => 'last_owner'];
	}
	$before = member_role($pdo, $packId, $member);
	// Mit der Rolle wechselt auch der Standard dessen, was jemand will – eine eigene Wahl bleibt. Besitzer:innen gehören
	// dauerhaft dazu: Ein Zeitraum aus der Zeit als Hundesitter:in bliebe sonst unsichtbar stehen, und nach seinem Ende
	// flöge die Person als neue Besitzer:in still hinaus (L03).
	if ($role === 'owner') {
		$pdo->prepare('UPDATE pack_members SET role = ?, access_from = NULL, access_until = NULL WHERE pack_id = ? AND account_id = ?')->execute([$role, $packId, $member]);
	} else {
		$pdo->prepare('UPDATE pack_members SET role = ? WHERE pack_id = ? AND account_id = ?')->execute([$role, $packId, $member]);
	}
	// Aus Hundesitter:in mit „nur das Nötige“ wird Besitzer:in: Was die Person bisher nicht sah, bekommt eine neue Revision,
	// sonst käme es auf ihrem Gerät nie an – es holt ab seiner Revision, und die ist längst darüber hinweg (L02).
	if ($before === 'sitter' && $role === 'owner' && pack_scope($pdo, $packId) === 'limited') pack_rerev_kinds($pdo, $packId, SITTER_PRIVATE_KINDS);
	return ['ok' => true];
}

/** Gibt allen Datensätzen dieser Arten je eine neue Revision; die Geräte holen sie beim nächsten Abgleich (wieder). */
function pack_rerev_kinds(PDO $pdo, int $packId, array $kinds): int
{
	if (!$kinds) return 0;
	$in = implode(',', array_fill(0, count($kinds), '?'));
	$own = !$pdo->inTransaction();
	if ($own) $pdo->beginTransaction();
	try {
		$rows = $pdo->prepare("SELECT kind, record_id FROM pack_records WHERE pack_id = ? AND kind IN ($in) ORDER BY rev");
		$rows->execute(array_merge([$packId], $kinds));
		$set = $pdo->prepare('UPDATE pack_records SET rev = ? WHERE pack_id = ? AND kind = ? AND record_id = ?');
		$n = 0;
		foreach ($rows->fetchAll() as $r) { $set->execute([next_rev($pdo, $packId), $packId, $r['kind'], $r['record_id']]); $n++; }
		if ($own) $pdo->commit();
		return $n;
	} catch (Throwable $e) {
		if ($own) $pdo->rollBack();
		throw $e;
	}
}

/**
 * Mitteilungen einstellen. `allowed` dürfen nur Besitzer:innen setzen (für jedes Mitglied), `wanted` nur das
 * Mitglied selbst. null lässt den jeweiligen Wert, wie er ist.
 */
function set_member_notify(PDO $pdo, int $packId, int $byAccount, int $member, ?array $allowed, ?array $wanted): array
{
	if (member_role($pdo, $packId, $member) === null) return ['error' => 'not_a_member'];
	if ($allowed !== null) {
		if (!is_owner($pdo, $packId, $byAccount)) return ['error' => 'not_owner'];
		$pdo->prepare('UPDATE pack_members SET notify_allowed = ? WHERE pack_id = ? AND account_id = ?')
			->execute([json_encode(array_values(array_intersect(NOTIFY_KINDS, $allowed))), $packId, $member]);
	}
	if ($wanted !== null) {
		if ($byAccount !== $member) return ['error' => 'not_yours'];
		$pdo->prepare('UPDATE pack_members SET notify_wanted = ? WHERE pack_id = ? AND account_id = ?')
			->execute([json_encode(array_values(array_intersect(NOTIFY_KINDS, $wanted))), $packId, $member]);
	}
	return ['ok' => true];
}

/**
 * Die Rudel eines Kontos, auf die es gerade zugreifen darf, älteste Mitgliedschaft zuerst. Ist der Zeitraum eines
 * Hundesitters vorbei, endet die Mitgliedschaft hier – bei der nächsten Anfrage des Kontos, ohne eigenen Zeitplan.
 * Hat er noch nicht begonnen, bleibt sie bestehen, zählt aber noch nicht (siehe account_upcoming).
 */
function account_packs(PDO $pdo, int $accountId): array
{
	$stmt = $pdo->prepare('SELECT pack_id, role, access_from, access_until FROM pack_members WHERE account_id = ? ORDER BY joined_at, pack_id');
	$stmt->execute([$accountId]);
	$out = [];
	foreach ($stmt->fetchAll() as $r) {
		if ($r['role'] !== 'sitter') {
			// Ein Zeitraum bei Besitzer:innen stammt aus der Zeit vor L03 – er gilt nicht (mehr) und wird entfernt.
			if ($r['access_from'] !== null || $r['access_until'] !== null) {
				$pdo->prepare('UPDATE pack_members SET access_from = NULL, access_until = NULL WHERE pack_id = ? AND account_id = ?')
					->execute([(int) $r['pack_id'], $accountId]);
			}
		} elseif (access_over($r['access_until'])) {
			leave_pack($pdo, $accountId, (int) $r['pack_id']);
			continue;
		} elseif (!access_started($r['access_from'])) {
			continue;
		}
		$out[] = (int) $r['pack_id'];
	}
	return $out;
}

/** Rudel, deren Betreuung noch nicht begonnen hat: [{id, role, from, until}]. */
function account_upcoming(PDO $pdo, int $accountId): array
{
	$stmt = $pdo->prepare("SELECT pack_id, role, access_from, access_until FROM pack_members WHERE account_id = ? AND role = 'sitter' AND access_from IS NOT NULL ORDER BY access_from");
	$stmt->execute([$accountId]);
	$out = [];
	foreach ($stmt->fetchAll() as $r) {
		if (access_started($r['access_from']) || access_over($r['access_until'])) continue;
		$out[] = ['id' => (int) $r['pack_id'], 'role' => (string) $r['role'], 'from' => $r['access_from'], 'until' => $r['access_until']];
	}
	return $out;
}

/**
 * Das Rudel, um das es in dieser Anfrage geht.
 *
 * Genannt (`pack`) und das Konto ist Mitglied → dieses. Nicht genannt → das
 * erste; hat das Konto noch keines, entsteht es jetzt. Genannt, aber kein
 * Mitglied → null; die Schnittstelle antwortet dann 403, statt still ein
 * anderes Rudel zu benutzen.
 */
function resolve_pack(PDO $pdo, int $accountId, ?int $requested): ?int
{
	$packs = account_packs($pdo, $accountId);
	if ($requested !== null && $requested > 0) {
		if (in_array($requested, $packs, true)) return $requested;
		// Mitglied, aber die Betreuung beginnt erst: kein Rauswurf – die App behält den Hund und zeigt den Beginn.
		$m = member_state($pdo, $requested, $accountId);
		if ($m !== null && $m['state'] === 'pending') respond(['error' => 'not_started', 'from' => $m['from']], 403);
		return null;
	}
	if ($packs) return $packs[0];
	// Nur eine Betreuung, die erst beginnt: kein eigenes Rudel anlegen, sondern dasselbe sagen wie bei genanntem Rudel.
	$upcoming = account_upcoming($pdo, $accountId);
	if ($upcoming) respond(['error' => 'not_started', 'from' => $upcoming[0]['from']], 403);
	return create_pack($pdo, $accountId);
}

function create_pack(PDO $pdo, int $accountId): int
{
	$now = time();
	$pdo->prepare('INSERT INTO packs (created_at, created_by) VALUES (?, ?)')->execute([$now, $accountId]);
	$packId = (int) $pdo->lastInsertId();
	$pdo->prepare('INSERT INTO pack_members (pack_id, account_id, joined_at) VALUES (?, ?, ?)')
		->execute([$packId, $accountId, $now]);
	return $packId;
}

/**
 * Mitglieder eines Rudels mit Anzeigename (ohne Namen „Rudelmitglied“ – nicht mehr der Teil der Adresse vor dem @, den
 * sonst alle Hundesitter:innen sahen). `$lastSeen`: „zuletzt aktiv“ mitgeben – nur für Besitzer:innen, die damit verwaiste
 * Konten erkennen; Hundesitter:innen und Link-Empfänger:innen erfahren nicht, wann wer aktiv war (SRV-21).
 */
function pack_members(PDO $pdo, int $packId, bool $lastSeen = true): array
{
	$stmt = $pdo->prepare(<<<'SQL'
		SELECT m.account_id, m.display_name, m.joined_at, m.role, m.notify_allowed, m.notify_wanted, m.access_from, m.access_until, a.email, a.last_seen_at
		FROM pack_members m JOIN accounts a ON a.id = m.account_id
		WHERE m.pack_id = ? ORDER BY m.joined_at, m.account_id
	SQL);
	$stmt->execute([$packId]);
	return array_map(function ($r) use ($lastSeen) {
		$d = notify_defaults((string) $r['role']);
		return [
			'id' => (int) $r['account_id'],
			'name' => member_name($r['display_name'], $r['email'] === null ? null : (string) $r['email']),
			'joinedAt' => (int) $r['joined_at'],
			'role' => (string) $r['role'],
			'notifyAllowed' => notify_list($r['notify_allowed'], $d['allowed']),
			'notifyWanted' => notify_list($r['notify_wanted'], $d['wanted']),
			// Betreuungszeitraum („JJJJ-MM-TT“), null: unbefristet.
			'from' => $r['access_from'],
			'until' => $r['access_until'],
		] + ($lastSeen ? [
			// Zuletzt aktiv (Sekunden, auf 15 Minuten genau): Ein verwaistes Konto im Rudel fällt so auf.
			'lastSeenAt' => $r['last_seen_at'] === null ? null : (int) $r['last_seen_at'],
		] : []);
	}, $stmt->fetchAll());
}

function member_name(?string $displayName, ?string $email = null): string
{
	$name = clean_display_name((string) $displayName);
	return $name !== '' ? $name : 'Rudelmitglied';
}

/**
 * Ein Anzeigename ohne Steuer- und Richtungszeichen (U+202E u. a. drehen Text um und täuschen in Mitteilungen anderer),
 * Leerraum zusammengefasst, höchstens 40 Zeichen. Der Verbinder U+200D bleibt – ohne ihn zerfielen Emoji-Folgen.
 */
function clean_display_name(string $name): string
{
	$name = preg_replace('/[\p{Cc}\x{061C}\x{200B}\x{200E}\x{200F}\x{202A}-\x{202E}\x{2060}-\x{2069}\x{FEFF}\x{2028}\x{2029}]/u', ' ', $name) ?? '';
	return mb_substr(trim(preg_replace('/\s+/u', ' ', $name) ?? ''), 0, 40);
}

/** Ein neuer Einladungslink; das Geheimnis steht nur im Link, in der Datenbank sein Hash. */
function create_invite(PDO $pdo, int $packId, int $accountId, string $role = 'sitter', ?string $from = null, ?string $until = null, ?array $short = null): array
{
	// Kurzer Link: Die Kennung kommt vom Gerät (aus dem Geheimnis im Link abgeleitet), hier steht davon nur der Hash.
	$secret = $short[0] ?? new_secret(24);
	$now = time();
	$role = in_array($role, PACK_ROLES, true) ? $role : 'sitter';
	// Einen Zeitraum gibt es nur für Hundesitter:innen: Besitzer:innen gehören dauerhaft dazu.
	if ($role !== 'sitter') { $from = null; $until = null; }
	$pdo->prepare('INSERT INTO pack_invites (token_hash, pack_id, created_by, created_at, expires_at, role, access_from, access_until, sealed_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
		->execute([secret_hash($secret), $packId, $accountId, $now, $now + INVITE_TTL, $role, $from, $until, $short[1] ?? null]);
	return ['secret' => $secret, 'expiresAt' => ($now + INVITE_TTL) * 1000];
}

/**
 * Was eine Einladung taugt: die Zeile oder ein Fehlercode (invite_unknown, invite_expired, invite_revoked).
 *
 * Eine Einladung gilt nur, solange die Person, die sie erstellt hat, Besitzer:in dieses Rudels ist: Wer entfernt wurde,
 * gegangen ist oder zur Hundesitter:in wurde, öffnet mit den eigenen alten Links niemandem mehr die Tür (SRV-02). `$accountId`: wer beitreten will –
 * ein aus diesem Rudel entferntes Konto kommt mit keinem Link hinein, der vor dem Entfernen entstand.
 */
function invite_check(PDO $pdo, string $secret, ?int $accountId): array
{
	$stmt = $pdo->prepare(<<<'SQL'
		SELECT i.pack_id, i.created_by, i.created_at, i.expires_at, i.role, i.access_from, i.access_until, i.sealed_key,
		       (SELECT role FROM pack_members m WHERE m.pack_id = i.pack_id AND m.account_id = i.created_by) AS creator_role
		FROM pack_invites i WHERE i.token_hash = ?
	SQL);
	$stmt->execute([secret_hash($secret)]);
	$invite = $stmt->fetch();
	if (!$invite) return ['error' => 'invite_unknown'];
	if ($invite['creator_role'] !== 'owner') return ['error' => 'invite_revoked'];
	if ($accountId !== null) {
		$ban = $pdo->prepare('SELECT banned_at FROM pack_bans WHERE pack_id = ? AND account_id = ?');
		$ban->execute([(int) $invite['pack_id'], $accountId]);
		$at = $ban->fetchColumn();
		if ($at !== false && (int) $invite['created_at'] < (int) $at) return ['error' => 'invite_revoked'];
	}
	if ((int) $invite['expires_at'] < time()) return ['error' => 'invite_expired'];
	// Ein Link für eine Betreuung, die schon vorbei ist, öffnet nichts mehr.
	if (access_over($invite['access_until'])) return ['error' => 'invite_expired'];
	return $invite;
}

/**
 * Vorschau einer Einladung, ohne beizutreten (S-04): Wer lädt ein, als was, für wann, wie viele sind schon dabei.
 * Den verschlüsselten Rudel-Schlüssel gibt es erst beim Beitreten.
 */
function peek_invite(PDO $pdo, string $secret, ?int $accountId): array
{
	$invite = invite_check($pdo, $secret, $accountId);
	if (isset($invite['error'])) return $invite;
	$packId = (int) $invite['pack_id'];
	$by = $pdo->prepare('SELECT display_name FROM pack_members WHERE pack_id = ? AND account_id = ?');
	$by->execute([$packId, (int) $invite['created_by']]);
	$count = $pdo->prepare('SELECT COUNT(*) FROM pack_members WHERE pack_id = ?');
	$count->execute([$packId]);
	return [
		'pack' => $packId,
		'role' => (string) $invite['role'],
		'from' => $invite['access_from'],
		'until' => $invite['access_until'],
		'invitedBy' => member_name($by->fetchColumn() ?: null),
		'members' => (int) $count->fetchColumn(),
		'expiresAt' => (int) $invite['expires_at'] * 1000,
		'already' => $accountId !== null && member_role($pdo, $packId, $accountId) !== null,
	];
}

/**
 * Tritt mit einer Einladung einem Rudel bei.
 *
 * Gibt das Rudel zurück oder einen Fehlercode. Eine Einladung gilt einen Tag für beliebig viele Personen (bis das Rudel
 * voll ist), damit ein Link etwa für beide Hundesitter reicht. used_at/used_by halten den letzten Beitritt fest.
 * Prüfen, Zählen und Eintragen in einer Schreibtransaktion: Parallele Beitritte kommen nicht über PACK_MAX_MEMBERS (SRV-22).
 */
function join_with_invite(PDO $pdo, int $accountId, string $secret): array
{
	$pdo->exec('BEGIN IMMEDIATE');
	try {
		$result = join_locked($pdo, $accountId, $secret);
		$pdo->exec('COMMIT');
		return $result;
	} catch (Throwable $e) {
		$pdo->exec('ROLLBACK');
		throw $e;
	}
}

function join_locked(PDO $pdo, int $accountId, string $secret): array
{
	$probe = $pdo->prepare('SELECT pack_id, sealed_key FROM pack_invites WHERE token_hash = ?');
	$probe->execute([secret_hash($secret)]);
	$known = $probe->fetch();
	if (!$known) return ['error' => 'invite_unknown'];
	$packId = (int) $known['pack_id'];
	// Schon Mitglied (auch mit einer Betreuung, die erst beginnt): nichts ändern, nur den Stand nennen.
	$m = member_state($pdo, $packId, $accountId);
	if ($m !== null && $m['state'] !== 'over') {
		return ['pack' => $packId, 'already' => true, 'role' => $m['role'], 'sealedKey' => $known['sealed_key']]
			+ ($m['state'] === 'pending' ? ['startsOn' => $m['from']] : []);
	}
	if ($m !== null) leave_pack($pdo, $accountId, $packId);   // abgelaufene Betreuung: neu beitreten

	$invite = invite_check($pdo, $secret, $accountId);
	if (isset($invite['error'])) return $invite;
	$count = $pdo->prepare('SELECT COUNT(*) FROM pack_members WHERE pack_id = ?');
	$count->execute([$packId]);
	if ((int) $count->fetchColumn() >= PACK_MAX_MEMBERS) return ['error' => 'pack_full'];

	$now = time();
	$role = (string) ($invite['role'] ?? 'sitter');
	$pdo->prepare('INSERT INTO pack_members (pack_id, account_id, joined_at, role, access_from, access_until) VALUES (?, ?, ?, ?, ?, ?)')
		->execute([$packId, $accountId, $now, $role, $invite['access_from'], $invite['access_until']]);
	$pdo->prepare('UPDATE pack_invites SET used_at = ?, used_by = ? WHERE token_hash = ?')
		->execute([$now, $accountId, secret_hash($secret)]);
	// Die App fragt nur Besitzer:innen, ob ein Hund auf ihrem Gerät derselbe ist; Hundesitter:innen bekommen einen weiteren Hund.
	// Bei kurzen Links der verschlüsselte Rudel-Schlüssel: Nur wer das Geheimnis aus dem Link hat, kann ihn öffnen.
	return ['pack' => $packId, 'already' => false, 'role' => $role, 'sealedKey' => $invite['sealed_key']]
		+ ($role === 'sitter' && !access_started($invite['access_from']) ? ['startsOn' => $invite['access_from']] : []);
}

/**
 * Ein Mitglied entfernen – nur Besitzer:innen, nicht sich selbst (dafür gibt es „verlassen“). Das Konto verliert sofort
 * den Zugang zu allem, was der Server hat; seine Geräte bekommen keine Mitteilungen des Rudels mehr. Was es schon
 * geladen hat, bleibt auf seinen Geräten – das lässt sich nicht zurückholen, und der Rudel-Schlüssel bleibt derselbe
 * (bewusst, siehe SECURITY.md). Damit es nicht einfach wiederkommt (SRV-02): Seine eigenen Einladungen verfallen, und
 * mit keinem Link, der vor diesem Moment entstand, kommt es wieder hinein. Ein neuer Link von Besitzer:innen geht.
 */
function remove_member(PDO $pdo, int $packId, int $byAccount, int $member): array
{
	if (!is_owner($pdo, $packId, $byAccount)) return ['error' => 'not_owner'];
	if ($member === $byAccount) return ['error' => 'use_leave'];
	if (member_role($pdo, $packId, $member) === null) return ['error' => 'not_a_member'];
	$pdo->prepare('DELETE FROM pack_members WHERE pack_id = ? AND account_id = ?')->execute([$packId, $member]);
	$pdo->prepare('INSERT OR REPLACE INTO pack_bans (pack_id, account_id, banned_at) VALUES (?, ?, ?)')->execute([$packId, $member, time()]);
	$pdo->prepare('UPDATE pack_invites SET expires_at = ? WHERE pack_id = ? AND created_by = ? AND expires_at > ?')
		->execute([time() - 1, $packId, $member, time()]);
	return ['ok' => true];
}

/** Macht alle noch gültigen Einladungslinks des Rudels ungültig; gibt zurück, wie viele es waren. */
function revoke_invites(PDO $pdo, int $packId): int
{
	$now = time();
	$s = $pdo->prepare('UPDATE pack_invites SET expires_at = ? WHERE pack_id = ? AND expires_at > ?');
	$s->execute([$now - 1, $packId, $now]);
	return $s->rowCount();
}

/** Wie viele Einladungslinks noch gelten. */
function open_invites(PDO $pdo, int $packId): int
{
	$s = $pdo->prepare('SELECT COUNT(*) FROM pack_invites WHERE pack_id = ? AND expires_at > ?');
	$s->execute([$packId, time()]);
	return (int) $s->fetchColumn();
}

/**
 * Verlässt ein Rudel. Geht das letzte Mitglied, verschwindet das Rudel mit allen Daten – niemand könnte sie sonst je
 * wieder lesen oder löschen. Ein Konto ohne Rudel bekommt beim nächsten Zugriff ein neues, leeres.
 *
 * `$transferTo`: ein anderes Mitglied, das vorher Besitzer:in wird („Rudel übertragen“). Automatisch befördert
 * wird niemand mehr – früher wurde beim Gehen der letzten Besitzer:in das älteste Mitglied Besitzer:in, auch mit der
 * Rolle Hundesitter:in und „nur das Nötige“, und sah damit plötzlich Tagebuch und Gesundheit (SRV-06). Ohne Übertragung
 * bleibt das Rudel ohne Besitzer:in; Hundesitter:innen behalten ihren Zugang bis zum Ende ihres Zeitraums.
 */
function leave_pack(PDO $pdo, int $accountId, int $packId, ?int $transferTo = null): array
{
	if ($transferTo !== null && $transferTo !== $accountId) {
		$role = member_role($pdo, $packId, $transferTo);
		if ($role === null) return ['error' => 'not_a_member'];
		if ($role !== 'owner') {
			$pdo->prepare("UPDATE pack_members SET role = 'owner', access_from = NULL, access_until = NULL WHERE pack_id = ? AND account_id = ?")
				->execute([$packId, $transferTo]);
			if (pack_scope($pdo, $packId) === 'limited') pack_rerev_kinds($pdo, $packId, SITTER_PRIVATE_KINDS);
		}
	}
	$pdo->prepare('DELETE FROM pack_members WHERE pack_id = ? AND account_id = ?')->execute([$packId, $accountId]);
	$roles = array_column(pack_members($pdo, $packId), 'role');
	$left = count($roles);
	if ($left === 0) $pdo->prepare('DELETE FROM packs WHERE id = ?')->execute([$packId]);
	return ['ok' => true, 'packRemoved' => $left === 0, 'ownerless' => $left > 0 && !in_array('owner', $roles, true)];
}

/** Hat das Rudel noch Besitzer:innen? */
function pack_ownerless(PDO $pdo, int $packId): bool
{
	$s = $pdo->prepare("SELECT COUNT(*) FROM pack_members WHERE pack_id = ? AND role = 'owner'");
	$s->execute([$packId]);
	return (int) $s->fetchColumn() === 0;
}

/** Der Name, unter dem jemand im Rudel erscheint („Anna“). */
function set_display_name(PDO $pdo, int $accountId, int $packId, string $name): void
{
	$name = clean_display_name($name);
	$pdo->prepare('UPDATE pack_members SET display_name = ? WHERE pack_id = ? AND account_id = ?')
		->execute([$name === '' ? null : $name, $packId, $accountId]);
}

/**
 * Nächste Revision des Rudels. Fortlaufend je Rudel: Die Zahl sagt jedem
 * Gerät genau, wie viel es verpasst hat.
 */
/**
 * Die nächste Revision des Rudels. Sie steigt nur: Der Zähler steht im Rudel selbst, damit
 * gelöschte Zeilen (Klartext nach dem Umzug) ihn nicht zurückdrehen – sonst verpasste ein
 * Gerät, das schon weiter war, alles Neue.
 */
function next_rev(PDO $pdo, int $packId): int
{
	$stmt = $pdo->prepare('SELECT MAX(COALESCE((SELECT MAX(rev) FROM pack_records WHERE pack_id = ?), 0), COALESCE(rev, 0)) FROM packs WHERE id = ?');
	$stmt->execute([$packId, $packId]);
	$next = (int) $stmt->fetchColumn() + 1;
	$pdo->prepare('UPDATE packs SET rev = ? WHERE id = ?')->execute([$next, $packId]);
	return $next;
}

/** Das Rudel nimmt nur noch verschlüsselte Datensätze an. */
function pack_sealed(PDO $pdo, int $packId): bool
{
	$s = $pdo->prepare('SELECT sealed_at IS NOT NULL FROM packs WHERE id = ?');
	$s->execute([$packId]);
	return (bool) $s->fetchColumn();
}

function pack_has_sealed_records(PDO $pdo, int $packId): bool
{
	$s = $pdo->prepare("SELECT 1 FROM pack_records WHERE pack_id = ? AND payload LIKE '{\"e\":%' LIMIT 1");
	$s->execute([$packId]);
	return $s->fetchColumn() !== false;
}

/** `{"e": "<Base64>"}` und sonst nichts – so sieht ein verschlüsselter Datensatz aus. */
function is_sealed_payload($payload): bool
{
	return is_array($payload) && count($payload) === 1 && isset($payload['e']) && is_string($payload['e'])
		&& preg_match('/^[A-Za-z0-9+\/]+={0,2}$/', $payload['e']) === 1;
}

