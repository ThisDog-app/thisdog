<?php
declare(strict_types=1);

/**
 * Mitteilungen an die Geräte eines Rudels über Apple Push (APNs).
 *
 * Braucht in `stella-daten/config.php` vier Werte: APNS_KEY_ID, APNS_TEAM_ID,
 * APNS_KEY_FILE (Pfad zur .p8-Datei, am besten in stella-daten) und
 * APNS_TOPIC (die Kennung der App, „app.thisDog“). Fehlt einer davon, wird
 * nichts verschickt – der Abgleich funktioniert trotzdem, nur ohne Mitteilung.
 *
 * Eine Mitteilung ist nie die Daten selbst: Sie sagt, dass sich etwas geändert
 * hat, und weckt die App, die dann den neuen Stand abholt. So steht nichts
 * über den Hund in Apples Systemen.
 */

require_once __DIR__ . '/lib.php';
require_once __DIR__ . '/lib-pack.php';

function push_configured(): bool
{
	foreach (['APNS_KEY_ID', 'APNS_TEAM_ID', 'APNS_KEY_FILE', 'APNS_TOPIC'] as $k) {
		if ((string) cfg($k, '') === '') return false;
	}
	return is_readable((string) cfg('APNS_KEY_FILE'));
}

/**
 * Merkt sich ein Gerät für Mitteilungen. Dieselbe Kennung wandert mit, wenn sich jemand anderes anmeldet.
 * `$platform`: 'apns' (Mitteilungen) oder 'apns-live' (Push-to-Start der Live-Aktivität einer Runde – bekommt nur
 * `live_start`, nie Rudel-Mitteilungen). `$sessionHash`: die Sitzung, unter der registriert wurde; Abmelden trägt aus.
 */
function register_device(PDO $pdo, int $accountId, string $token, string $environment, string $platform = 'apns', ?string $sessionHash = null): void
{
	$now = time();
	$pdo->prepare(<<<'SQL'
		INSERT INTO push_devices (token, account_id, platform, environment, created_at, last_seen_at, session_hash)
		VALUES (?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(token) DO UPDATE SET account_id = excluded.account_id, platform = excluded.platform,
			environment = excluded.environment, last_seen_at = excluded.last_seen_at, session_hash = excluded.session_hash
	SQL)->execute([$token, $accountId, $platform, $environment, $now, $now, $sessionHash]);
}

/** Trägt eine Kennung aus; mit `$accountId` nur, wenn sie diesem Konto gehört. */
function unregister_device(PDO $pdo, string $token, ?int $accountId = null): void
{
	if ($accountId === null) {
		$pdo->prepare('DELETE FROM push_devices WHERE token = ?')->execute([$token]);
	} else {
		$pdo->prepare('DELETE FROM push_devices WHERE token = ? AND account_id = ?')->execute([$token, $accountId]);
	}
}

/** Konten, die im Rudel gerade etwas bekommen: Besitzer:innen und Hundesitter:innen innerhalb ihres Zeitraums. */
function active_member_ids(PDO $pdo, int $packId): array
{
	$s = $pdo->prepare('SELECT account_id, role, access_from, access_until FROM pack_members WHERE pack_id = ?');
	$s->execute([$packId]);
	$out = [];
	foreach ($s->fetchAll() as $r) {
		if ($r['role'] === 'sitter' && (access_over($r['access_until']) || !access_started($r['access_from']))) continue;
		$out[] = (int) $r['account_id'];
	}
	return $out;
}

/**
 * Sagt den anderen Rudelmitgliedern, was sich geändert hat.
 *
 * Eigene Geräte bekommen nur das stille Wecken (sie sollen den Stand holen,
 * aber niemand will über die eigene Änderung benachrichtigt werden). Die
 * anderen bekommen eine sichtbare Mitteilung, wenn es um Termine geht.
 */
function notify_pack_change(PDO $pdo, int $packId, int $byAccount, array $changes): void
{
	if (!push_configured()) return;

	$members = pack_members($pdo, $packId);
	$byName = 'Jemand aus dem Rudel';
	foreach ($members as $m) if ($m['id'] === $byAccount) $byName = $m['name'];
	$said = change_alert($byName, $changes, false);
	// Füttern und Gaben: höchstens eine sichtbare Mitteilung je Person und Rudel in 30 Minuten. Weitere Geräte werden
	// trotzdem still geweckt und holen den Stand – nur das Telefon klingelt nicht bei jedem Tipp.
	if ($said !== null && in_array($said['say'] ?? '', ['feed', 'med'], true)
		&& !rate_ok('alltag_push_' . $packId . '_' . $byAccount, 1, 1800, false)) {
		$said = null;
	}
	// Reaktionen: höchstens eine sichtbare Mitteilung je Person und Rudel in zehn Minuten – wer fünf Fotos mit einem Herz
	// versieht, soll nicht fünfmal klingeln.
	if ($said !== null && str_starts_with($said['say'] ?? '', 'react_')
		&& !rate_ok('react_push_' . $packId . '_' . $byAccount, 1, 600, false)) {
		$said = null;
	}
	// Hundesitter mit „nur das Nötige“ erfahren nichts über Arten, die sie nicht sehen dürfen – auch nicht „hat etwas ins
	// Gesundheitstagebuch geschrieben“ (SRV-28, L35). Für sie zählt nur, was übrig bleibt.
	$limited = pack_scope($pdo, $packId) === 'limited';
	$saidLimited = $said === null ? null : change_alert($byName, $changes, true);
	// Wer welche Art sichtbar bekommt, legen Rolle und Einstellungen im Rudel fest; alle anderen
	// Geräte werden nur still geweckt, damit sie den neuen Stand holen.
	$wants = pack_notify_map($pdo, $packId);
	$roles = array_column($members, 'role', 'id');

	// Hundesitter außerhalb ihres Zeitraums bekommen gar nichts, auch kein stilles Wecken (SRV-09).
	$ids = active_member_ids($pdo, $packId);
	if (!$ids) return;
	$in = implode(',', array_fill(0, count($ids), '?'));
	$stmt = $pdo->prepare("SELECT token, account_id, environment FROM push_devices WHERE platform = 'apns' AND account_id IN ($in)");
	$stmt->execute($ids);

	foreach ($stmt->fetchAll() as $d) {
		$own = (int) $d['account_id'] === $byAccount;
		$mine = $limited && ($roles[(int) $d['account_id']] ?? '') === 'sitter' ? $saidLimited : $said;
		$alert = $mine === null ? null : ['title' => $mine['title'], 'body' => $mine['body']];
		$shows = !$own && $alert !== null && in_array($mine['kind'], $wants[(int) $d['account_id']] ?? [], true);
		$payload = change_payload($packId, $byAccount, $shows ? $mine : null);
		$status = apns_send((string) $d['token'], (string) $d['environment'], $payload, !$shows);
		// 410: Das Gerät gibt es unter dieser Kennung nicht mehr (App gelöscht).
		if ($status === 410 || $status === 400) unregister_device($pdo, (string) $d['token']);
	}
}

/**
 * Die Nutzdaten an ein Gerät. Ohne `$said` nur das stille Wecken. Mit `$said` dazu die Mitteilung und, worum es geht:
 * `kind` (termine, tagebuch, gesundheit, bericht, alltag) und, wenn genau ein Datensatz gemeint ist, `ref` – seine
 * Kennung, die der Server ohnehin kennt (nie ein Inhalt: der ist Ende-zu-Ende verschlüsselt). Damit führt das
 * Antippen zur passenden Ansicht; ältere Apps übergehen die Schlüssel.
 */
function change_payload(int $packId, int $byAccount, ?array $said): array
{
	$payload = ['aps' => ['content-available' => 1], 'pack' => $packId, 'by' => $byAccount];
	if ($said === null) return $payload;
	$payload['aps']['alert'] = ['title' => $said['title'], 'body' => $said['body']];
	$payload['aps']['sound'] = 'default';
	// Das Gerät ergänzt Bild und Namen der Person (Mitteilungs-Erweiterung) – der Server kennt sie nicht.
	$payload['aps']['mutable-content'] = 1;
	$payload['kind'] = $said['kind'];
	if (($said['ref'] ?? '') !== '') $payload['ref'] = (string) $said['ref'];
	// `say`: was geschehen ist, als Code. Das Gerät baut daraus den Text mit dem Namen des Hundes (den kennt der Server
	// nicht – er steht nur verschlüsselt im Profil) und in der Sprache des Geräts; `body` bleibt für ältere Apps.
	if (($said['say'] ?? '') !== '') $payload['say'] = (string) $said['say'];
	if (isset($said['n'])) $payload['n'] = (int) $said['n'];
	// `item`: der Eintrag im Feed („report/<id>“, „walk/<id>“, „care/<id>“) – Antippen öffnet ihn dort.
	if (($said['item'] ?? '') !== '') $payload['item'] = (string) $said['item'];
	return $payload;
}

/**
 * Was eine Änderung sichtbar meldet, oder null. `$limitedSitter`: für Hundesitter:innen mit „nur das Nötige“ – Arten, die sie
 * nicht sehen dürfen, zählen dann nicht mit (kein „hat etwas ins Gesundheitstagebuch geschrieben“, SRV-28).
 */
function change_alert(string $who, array $changes, bool $limitedSitter): ?array
{
	if ($limitedSitter) $changes = array_values(array_filter($changes, fn($c) => !in_array($c['kind'], SITTER_PRIVATE_KINDS, true)));
	return change_text($who, $changes) ?? everyday_text($who, $changes);
}

/**
 * „Anna hat einen Termin eingetragen“ – oder null, wenn es nichts zu sagen gibt.
 * Den Titel kennt der Server nicht: Die Datensätze sind Ende-zu-Ende verschlüsselt.
 */
function change_text(string $who, array $changes): ?array
{
	$events = array_values(array_filter($changes, fn($c) => $c['kind'] === 'event'));
	if (count($events) === 1) {
		$c = $events[0];
		$what = 'einen Termin';
		$verb = $c['deleted'] ? 'gelöscht' : ($c['new'] ? 'eingetragen' : 'geändert');
		$say = $c['deleted'] ? 'event_deleted' : ($c['new'] ? 'event_new' : 'event_changed');
		$said = ['title' => $who, 'body' => "hat $what $verb.", 'kind' => 'termine', 'say' => $say];
		// Den Termin öffnen kann das Gerät nur, solange es ihn gibt.
		if (!$c['deleted'] && (string) ($c['id'] ?? '') !== '') $said['ref'] = (string) $c['id'];
		return $said;
	}
	if (count($events) > 1) return ['title' => $who, 'body' => 'hat ' . count($events) . ' Termine geändert.', 'kind' => 'termine', 'say' => 'events', 'n' => count($events)];
	// Abstimmung am Termin: Kommentar und Übernahme (nur, was neu dazukommt; „niemand“ ist ein Grabstein und meldet nichts).
	$fresh = fn(string $kind) => array_filter($changes, fn($c) => $c['kind'] === $kind && !$c['deleted']);
	if (array_filter($fresh('comment'), fn($c) => $c['new'])) return ['title' => $who, 'body' => 'hat einen Termin kommentiert.', 'kind' => 'termine', 'say' => 'event_comment'];
	// Neutral: Wer einträgt, kann sich selbst oder jemand anderen einteilen – das sieht der Server nicht (L35).
	if ($fresh('take')) return ['title' => $who, 'body' => 'hat eingeteilt, wer einen Termin übernimmt.', 'kind' => 'termine', 'say' => 'event_take'];
	// Ein neuer Eintrag im Gesundheitstagebuch ist meist etwas, das die anderen sofort wissen sollten.
	$notes = array_filter($changes, fn($c) => $c['kind'] === 'notes' && $c['new'] && !$c['deleted']);
	if ($notes) return ['title' => $who, 'body' => 'hat etwas ins Gesundheitstagebuch geschrieben.', 'kind' => 'tagebuch', 'say' => 'diary'];
	$health = array_filter($changes, fn($c) => in_array($c['kind'], ['vaccinations', 'deworming', 'meds', 'weight', 'notes'], true));
	if ($health) return ['title' => $who, 'body' => 'hat Gesundheitsdaten eingetragen.', 'kind' => 'gesundheit', 'say' => 'health'];
	return null;
}

/**
 * Wozu eine Reaktion oder ein Kommentar im Feed gehört, aus der Kennung („report/<id>@5“, „walk/<id>#k3j2“):
 * [Art, Kennung] oder null. Die Kennung des Eintrags kennt der Server ohnehin.
 */
function feed_target(string $id): ?array
{
	if (!preg_match('~^(report|walk|care)/(.+)[@#][^@#]*$~', $id, $m)) return null;
	return [$m[1], $m[2]];
}

/** Alltag: Bericht, Runde, Füttern, Gabe – nur, was neu dazukommt (eine korrigierte Notiz an der Runde meldet nichts). */
function everyday_text(string $who, array $changes): ?array
{
	$fresh = fn(string $kind) => array_values(array_filter($changes, fn($c) => $c['kind'] === $kind && $c['new'] && !$c['deleted']));
	$reports = $fresh('report');
	if ($reports) {
		$said = ['title' => $who, 'body' => 'hat einen Bericht geschickt.', 'kind' => 'bericht', 'say' => 'report'];
		if (count($reports) === 1 && (string) ($reports[0]['id'] ?? '') !== '') {
			$said['ref'] = (string) $reports[0]['id'];
			$said['item'] = 'report/' . $reports[0]['id'];
		}
		return $said;
	}
	// Kommentare im Feed: zum Bericht unter „Berichte“, zu Runde und Versorgung unter „Alltag“.
	$replies = $fresh('reply');
	if ($replies) {
		$target = feed_target((string) ($replies[0]['id'] ?? ''));
		$on = $target[0] ?? 'report';
		$said = ['title' => $who, 'body' => match ($on) { 'walk' => 'hat eine Runde kommentiert.', 'care' => 'hat einen Eintrag kommentiert.', default => 'hat einen Bericht kommentiert.' },
			'kind' => $on === 'report' ? 'bericht' : 'alltag', 'say' => 'reply_' . $on];
		if ($target) { $said['item'] = $target[0] . '/' . $target[1]; if ($on === 'report') $said['ref'] = $target[1]; }
		return $said;
	}
	$walks = $fresh('walk');
	if ($walks) {
		$said = ['title' => $who, 'body' => 'war mit dem Hund unterwegs.', 'kind' => 'alltag', 'say' => 'walk'];
		if (count($walks) === 1 && (string) ($walks[0]['id'] ?? '') !== '') $said['item'] = 'walk/' . $walks[0]['id'];
		return $said;
	}
	$care = $fresh('care');
	if ($care) {
		$med = array_filter($care, fn($c) => str_contains((string) ($c['id'] ?? ''), '_med_'));
		$said = count($med) === count($care)
			? ['title' => $who, 'body' => 'hat das Medikament gegeben.', 'kind' => 'alltag', 'say' => 'med']
			: ['title' => $who, 'body' => 'hat gefüttert.', 'kind' => 'alltag', 'say' => 'feed'];
		if (count($care) === 1 && (string) ($care[0]['id'] ?? '') !== '') $said['item'] = 'care/' . $care[0]['id'];
		return $said;
	}
	// Reaktionen zuletzt: Ein Herz ist nett, aber nie wichtiger als etwas, das wirklich passiert ist.
	$reactions = $fresh('reaction');
	if ($reactions) {
		$target = feed_target((string) ($reactions[0]['id'] ?? ''));
		$on = $target[0] ?? 'report';
		$said = ['title' => $who, 'body' => match ($on) { 'walk' => 'hat auf eine Runde reagiert.', 'care' => 'hat auf einen Eintrag reagiert.', default => 'hat auf einen Bericht reagiert.' },
			'kind' => $on === 'report' ? 'bericht' : 'alltag', 'say' => 'react_' . $on];
		if ($target) { $said['item'] = $target[0] . '/' . $target[1]; if ($on === 'report') $said['ref'] = $target[1]; }
		return $said;
	}
	return null;
}

/**
 * Eine sichtbare Mitteilung an alle im Rudel, die diese Art bekommen wollen und dürfen.
 * `$except`: wer sie ausgelöst hat (bekommt nichts). `$what`: worum es genau geht (entlaufen, notfallpass) – sagt dem
 * Gerät, wohin das Antippen führt; ohne steht dort die Art.
 */
function notify_pack_alert(PDO $pdo, int $packId, string $kind, array $alert, ?int $except = null, bool $urgent = false, string $what = ''): void
{
	if (!push_configured()) return;
	$wants = pack_notify_map($pdo, $packId);
	$ids = array_keys(array_filter($wants, fn($kinds, $id) => $id !== $except && in_array($kind, $kinds, true), ARRAY_FILTER_USE_BOTH));
	if (!$ids) return;
	$in = implode(',', array_fill(0, count($ids), '?'));
	$stmt = $pdo->prepare("SELECT token, environment FROM push_devices WHERE platform = 'apns' AND account_id IN ($in)");
	$stmt->execute($ids);
	foreach ($stmt->fetchAll() as $d) {
		$status = apns_send((string) $d['token'], (string) $d['environment'], alert_payload($packId, $what !== '' ? $what : $kind, $alert, $urgent), false);
		if ($status === 410 || $status === 400) unregister_device($pdo, (string) $d['token']);
	}
}

/** Die Nutzdaten einer Meldung an das Rudel: die Mitteilung, dazu `kind` und `pack` für das Ziel beim Antippen. */
function alert_payload(int $packId, string $kind, array $alert, bool $urgent): array
{
	$aps = ['alert' => $alert, 'sound' => 'default'];
	if ($urgent) $aps['interruption-level'] = 'time-sensitive';
	return ['aps' => $aps, 'kind' => $kind, 'pack' => $packId];
}

/** Schickt eine Mitteilung; gibt den HTTP-Status zurück (0 bei Netzfehler). */
function apns_send(string $token, string $environment, array $payload, bool $silent): int
{
	if (!function_exists('curl_init') || !defined('CURL_HTTP_VERSION_2_0')) return 0;
	$host = $environment === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com';
	$ch = curl_init("$host/3/device/" . rawurlencode($token));
	curl_setopt_array($ch, [
		CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_2_0,
		CURLOPT_POST => true,
		CURLOPT_POSTFIELDS => json_encode($payload, JSON_UNESCAPED_UNICODE),
		CURLOPT_RETURNTRANSFER => true,
		CURLOPT_TIMEOUT => 8,
		CURLOPT_HTTPHEADER => [
			'authorization: bearer ' . apns_jwt(),
			'apns-topic: ' . cfg('APNS_TOPIC'),
			'apns-push-type: ' . ($silent ? 'background' : 'alert'),
			'apns-priority: ' . ($silent ? '5' : '10'),
		],
	]);
	$body = curl_exec($ch);
	$status = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
	curl_close($ch);
	if ($status !== 200) error_log('[stella] APNs ' . $status . ': ' . (is_string($body) ? $body : ''));
	return $status;
}

/**
 * Startet die Live-Aktivität einer Runde (Push-to-Start). `$state` ist der ContentState der App, so wie
 * ActivityKit ihn liest: Zeitpunkte als Sekunden seit 2001 (Swifts Standard für Date).
 */
function apns_live_start(string $token, string $environment, array $state): int
{
	if (!function_exists('curl_init') || !defined('CURL_HTTP_VERSION_2_0')) return 0;
	$host = $environment === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com';
	$payload = ['aps' => [
		'timestamp' => time(),
		'event' => 'start',
		'content-state' => $state,
		'attributes-type' => 'WalkActivityAttributes',
		'attributes' => ['dogName' => ''],
		'alert' => ['title' => 'Runde läuft', 'body' => 'Auf der Watch gestartet.'],
		// Bleibt die Watch stumm, gilt die Anzeige nach einer Stunde als veraltet.
		'stale-date' => time() + 3600,
	]];
	$ch = curl_init("$host/3/device/" . rawurlencode($token));
	curl_setopt_array($ch, [
		CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_2_0,
		CURLOPT_POST => true,
		CURLOPT_POSTFIELDS => json_encode($payload, JSON_UNESCAPED_UNICODE),
		CURLOPT_RETURNTRANSFER => true,
		CURLOPT_TIMEOUT => 8,
		CURLOPT_HTTPHEADER => [
			'authorization: bearer ' . apns_jwt(),
			'apns-topic: ' . cfg('APNS_TOPIC') . '.push-type.liveactivity',
			'apns-push-type: liveactivity',
			'apns-priority: 10',
		],
	]);
	$body = curl_exec($ch);
	$status = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
	curl_close($ch);
	if ($status !== 200) error_log('[stella] APNs live ' . $status . ': ' . (is_string($body) ? $body : ''));
	return $status;
}

/**
 * Der Anmeldenachweis bei Apple: ein mit dem .p8-Schlüssel signiertes JWT.
 * Apple will es höchstens stündlich neu; es wird 50 Minuten zwischengespeichert.
 */
function apns_jwt(): string
{
	$cache = data_file('apns-jwt.json');
	$cached = @json_decode((string) @file_get_contents($cache), true);
	if (is_array($cached) && ($cached['at'] ?? 0) > time() - 3000) return (string) $cached['jwt'];

	$b64 = fn(string $s) => rtrim(strtr(base64_encode($s), '+/', '-_'), '=');
	$head = $b64(json_encode(['alg' => 'ES256', 'kid' => cfg('APNS_KEY_ID')]));
	$claims = $b64(json_encode(['iss' => cfg('APNS_TEAM_ID'), 'iat' => time()]));
	$key = openssl_pkey_get_private((string) file_get_contents((string) cfg('APNS_KEY_FILE')));
	openssl_sign("$head.$claims", $der, $key, OPENSSL_ALGO_SHA256);
	$jwt = "$head.$claims." . $b64(der_to_raw_signature($der));
	@file_put_contents($cache, json_encode(['jwt' => $jwt, 'at' => time()]));
	return $jwt;
}

/** OpenSSL liefert ES256 als DER; JWT verlangt die 64 Byte r‖s. */
function der_to_raw_signature(string $der): string
{
	$pos = 2;
	$read = function () use ($der, &$pos): string {
		$pos++; // 0x02 INTEGER
		$len = ord($der[$pos++]);
		$v = substr($der, $pos, $len);
		$pos += $len;
		return str_pad(ltrim($v, "\x00"), 32, "\x00", STR_PAD_LEFT);
	};
	return $read() . $read();
}
