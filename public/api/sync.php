<?php
declare(strict_types=1);

/**
 * Abgleich zwischen Geräten und zwischen den Mitgliedern eines Rudels.
 *
 *   GET  ?action=pull&since=<rev>[&pack=<id>]   → alles, was seit dieser Revision neu ist
 *   POST ?action=push[&pack=<id>] {records:[…]} → eigene Änderungen abliefern
 *   POST ?action=wipe[&pack=<id>]               → alles im Rudel löschen
 *
 * Ohne `pack` gilt das erste Rudel des Kontos – so arbeitet die Web-App,
 * die von Rudeln nichts weiß, unverändert weiter.
 *
 * Abgeglichen wird datensatzweise, nicht als Gesamtstand. Zwei Geräte, die
 * unabhängig voneinander je einen Termin anlegen, behalten damit beide –
 * bei einem Gesamtstand würde der zuletzt hochgeladene den anderen löschen.
 *
 * Trifft dieselbe Kennung von zwei Seiten aufein­ander, gewinnt der jüngere
 * Zeitstempel. Uhren gehen unterschiedlich, aber die Alternative wäre eine
 * Konfliktanzeige für jede Kleinigkeit – das will bei einem Hundekalender
 * niemand bedienen.
 */

require_once __DIR__ . '/lib.php';
require_once __DIR__ . '/lib-db.php';
require_once __DIR__ . '/lib-pack.php';
require_once __DIR__ . '/lib-push.php';
require_once __DIR__ . '/auth-session.php';

/** Was abgeglichen wird. Alles andere lehnt der Server ab. */
const KINDS = [
	'event', 'weight', 'vaccinations', 'deworming', 'meds', 'favorite',
	'profile', 'settings', 'checks', 'walk', 'avatar', 'friendkey', 'checkin', 'notes',
	'care', 'handover', 'heat', 'doc', 'report',
	// Am Termin: wer ein Vorkommen übernimmt, und Kommentare dazu – eigene Datensätze, damit niemand den Termin überschreibt.
	'take', 'comment',
	// Im Feed: Reaktionen (eine je Person und Eintrag, Kennung „<art>/<id>@<konto>“) und Kommentare („<art>/<id>#<zufall>“)
	// zu Berichten, Runden und Versorgung. Eigene Datensätze wie am Termin – niemand überschreibt den Bericht eines anderen.
	'reaction', 'reply',
];

/** Obergrenzen, damit ein fehlerhafter Client den Speicher nicht flutet. */
const MAX_RECORDS = 2000;
/** So viele Datensätze je Abholen; die Abfrage nennt dieselbe Zahl. */
const PULL_LIMIT = 5000;
/** Verschlüsselt und als Base64 ist ein Datensatz gut ein Drittel größer als im Klartext. */
const MAX_PAYLOAD = 28000;
/** Eine Runde trägt ihre Strecke mit; auch drei Stunden durch den Wald passen hinein. */
const MAX_PAYLOAD_WALK = 170000;
/** Ein Bild (Hund, Rudelmitglied, Foto im Gesundheitstagebuch): kleines JPEG, als Base64. */
const MAX_PAYLOAD_AVATAR = 110000;
/** Ein Dokument (Impfpass, Versicherung) muss lesbar bleiben: größeres JPEG. */
const MAX_PAYLOAD_DOC = 420000;
/** Ein Bericht mit Foto. */
const MAX_PAYLOAD_REPORT = 230000;
/**
 * So viele Einträge anderer darf ein Hundesitter je Stunde ändern oder löschen. Im Alltag sind es eine
 * Handvoll; die Grenze hält nur auf, wer mit einem weitergereichten Einladungslink alles leerräumen will.
 * Eigene Einträge und neue zählen nicht. Den Inhalt kann der Server nicht prüfen – er ist verschlüsselt.
 */
const SITTER_FOREIGN_PER_HOUR = 30;
/**
 * So viele neue Versorgungs-Einträge (Füttern, Gaben) darf ein Hundesitter je Rudel und Tag anlegen. Zwei, drei
 * Mahlzeiten und ein paar Gaben passen weit hinein; wer zum Spaß immer wieder „gefüttert“ tippt, nicht.
 */
const SITTER_CARE_PER_DAY = 12;
/**
 * So viele neue Datensätze (gleich welcher Art) darf ein Hundesitter je Rudel und Tag anlegen. Eine Woche Alltag mit
 * Runden, Berichten und Kommentaren bleibt weit darunter; wer mit einem gestohlenen Gerät oder Link das Rudel mit
 * tausenden großen Datensätzen zuschütten will, nicht (SRV-03).
 */
const SITTER_NEW_PER_DAY = 300;
/** Höchstens so viel liegt je Rudel auf dem Server (Summe der Datensätze, MB; PACK_QUOTA_MB); Löschen geht immer. */
define('PACK_QUOTA_BYTES', max(1, (int) cfg('PACK_QUOTA_MB', 200)) * 1024 * 1024);
/** Eine Seite beim Abholen endet nach etwa so vielen Bytes – sonst baute der Server tausende Dokumente auf einmal im Speicher auf. */
const PULL_MAX_BYTES = 8 * 1024 * 1024;

handle_preflight();
guard_origin();

try {
	$pdo = db();
	$session = current_session($pdo);
	if ($session === null) respond(['error' => 'not_signed_in'], 401);

	$accountId = (int) $session['account_id'];
	$requested = isset($_GET['pack']) ? (int) $_GET['pack'] : null;
	$packId = resolve_pack($pdo, $accountId, $requested);
	if ($packId === null) respond(['error' => 'not_a_member'], 403);

	$action = (string) ($_GET['action'] ?? '');

	// Hundesitter mit „nur das Nötige“: Diese Arten bekommen sie nicht und dürfen sie nicht schreiben. Verschlüsselt
	// sind sie trotzdem für alle mit dem Schlüssel – das hier ist Zugriffsschutz auf dem Server, keine Kryptografie.
	$hidden = hidden_kinds($pdo, $packId, $accountId);

	if ($action === 'pull') {
		respond(pull($pdo, $packId, (int) ($_GET['since'] ?? 0), $hidden));
	}
	if ($action === 'push') {
		if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') respond(['error' => 'method_not_allowed'], 405);
		$result = push($pdo, $packId, $accountId, json_input(), $hidden);
		if ($result['stored'] > 0) notify_pack_change($pdo, $packId, $accountId, $result['changes']);
		unset($result['changes']);
		respond($result);
	}
	if ($action === 'wipe') {
		if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') respond(['error' => 'method_not_allowed'], 405);
		// Alles löschen dürfen nur Besitzer:innen – sonst könnten Hundesitter:innen die Daten aller tilgen.
		if (!is_owner($pdo, $packId, $accountId)) respond(['error' => 'not_owner'], 403);
		respond(wipe($pdo, $packId, $accountId));
	}
	respond(['error' => 'unknown_action'], 404);
} catch (Throwable $e) {
	error_log('[stella] Abgleich: ' . $e->getMessage());
	respond(['error' => 'server_error'], 500);
}

function json_input(): array
{
	$raw = file_get_contents('php://input');
	if (!is_string($raw) || $raw === '') return [];
	$data = json_decode($raw, true);
	return is_array($data) ? $data : [];
}

/* ============================ Abholen ============================ */

function pull(PDO $pdo, int $packId, int $since, array $hidden = []): array
{
	$stmt = $pdo->prepare(<<<'SQL'
		SELECT kind, record_id, payload, updated_at, rev, changed_by, by_gone
		FROM pack_records WHERE pack_id = ? AND rev > ?
		ORDER BY rev LIMIT 5000
	SQL);
	$stmt->execute([$packId, $since]);

	$records = [];
	$rev = $since;
	$read = 0;
	$bytes = 0;
	$cut = false;
	foreach ($stmt as $row) {
		$size = strlen((string) $row['payload']);
		// Volle Seite nach Bytes: hier aufhören, die Revision bleibt beim letzten gelieferten Datensatz. Jeder Datensatz hat
		// seine eigene Revision, also schneidet die Grenze nichts ab.
		if ($read > 0 && $bytes + $size > PULL_MAX_BYTES) { $cut = true; break; }
		$read++;
		// Die Revision läuft auch über Verborgenes weiter, sonst holte das Gerät dieselbe Seite immer wieder.
		$rev = max($rev, (int) $row['rev']);
		if ($hidden && in_array($row['kind'], $hidden, true)) continue;
		$bytes += $size;
		$records[] = record_out($row);
	}
	$stmt->closeCursor();

	// Volle Seite: Es kommt noch mehr. Die App holt weiter, bevor sie etwas daraus schließt (etwa „das Rudel hat kein Profil“).
	return ['pack' => $packId, 'rev' => $rev, 'records' => $records, 'more' => $cut || $read >= PULL_LIMIT, 'serverTime' => time() * 1000];
}

/** Ein Datensatz, wie die Apps ihn lesen. `by`: wer zuletzt geändert hat; 0 = ein inzwischen gelöschtes Konto. */
function record_out(array $row): array
{
	return [
		'kind' => $row['kind'],
		'id' => $row['record_id'],
		'updatedAt' => (int) $row['updated_at'],
		'by' => (int) ($row['by_gone'] ?? 0) === 1 ? 0 : ($row['changed_by'] === null ? null : (int) $row['changed_by']),
		// Ein leerer Rumpf ist ein Grabstein: der Datensatz ist gelöscht.
		'payload' => $row['payload'] === null ? null : json_decode((string) $row['payload'], true),
	];
}

/* ============================ Abliefern ============================ */

function push(PDO $pdo, int $packId, int $accountId, array $body, array $hidden = []): array
{
	$incoming = $body['records'] ?? [];
	if (!is_array($incoming)) respond(['error' => 'bad_request'], 422);
	if (count($incoming) > MAX_RECORDS) respond(['error' => 'too_many_records'], 413);

	$since = (int) ($body['since'] ?? 0);
	$stored = 0;
	$sealed = pack_sealed($pdo, $packId);
	$changes = [];

	$sitter = !is_owner($pdo, $packId, $accountId);
	$refused = 0;
	// Was nicht gespeichert wurde, mit Grund – früher verwarf der Server still, und das Gerät hielt seine Fassung für
	// abgeglichen (L01, L07). Bei `stale` und `limit` steht die Fassung des Servers in derselben Antwort.
	$rejected = [];
	$serverCopy = [];
	$adjusted = [];
	$nowMs = (int) (microtime(true) * 1000);

	$pdo->beginTransaction();
	try {
		$read = $pdo->prepare('SELECT updated_at, payload, changed_by FROM pack_records WHERE pack_id = ? AND kind = ? AND record_id = ?');
		// Abgelehnt: Der Eintrag bekommt eine neue Revision und einen Stempel, der die Fassung des Geräts
		// schlägt. So holt sich das Gerät mit derselben Antwort den Stand des Servers zurück.
		$restore = $pdo->prepare('UPDATE pack_records SET updated_at = ?, rev = ? WHERE pack_id = ? AND kind = ? AND record_id = ?');
		$write = $pdo->prepare(<<<'SQL'
			INSERT INTO pack_records (pack_id, kind, record_id, payload, updated_at, rev, changed_by, by_gone)
			VALUES (:pack, :kind, :id, :payload, :updated, :rev, :by, 0)
			ON CONFLICT(pack_id, kind, record_id) DO UPDATE SET
				payload = excluded.payload,
				updated_at = excluded.updated_at,
				rev = excluded.rev,
				changed_by = excluded.changed_by,
				by_gone = 0
		SQL);
		$usage = $pdo->prepare('SELECT COALESCE(SUM(LENGTH(payload)), 0) FROM pack_records WHERE pack_id = ?');
		$usage->execute([$packId]);
		$used = (int) $usage->fetchColumn();

		foreach ($incoming as $record) {
			if (!is_array($record)) continue;
			$kind = is_string($record['kind'] ?? null) ? $record['kind'] : '';
			$id = is_string($record['id'] ?? null) || is_int($record['id'] ?? null) ? (string) $record['id'] : '';
			$asked = (int) ($record['updatedAt'] ?? 0);
			// Eine Uhr, die vorgeht, gewönne sonst jeden Konflikt – und machte den Datensatz unlöschbar. Den gekappten
			// Stempel bekommt das Gerät zurück (`adjusted`), sonst übernähme es spätere Änderungen anderer nie (L41).
			$updated = min($asked, $nowMs + 5 * 60 * 1000);
			$reject = function (string $reason) use (&$rejected, $kind, $id): void {
				if (count($rejected) < MAX_RECORDS) $rejected[] = ['kind' => $kind, 'id' => $id, 'reason' => $reason];
			};

			if (!in_array($kind, KINDS, true)) { $reject('unknown_kind'); continue; }
			if ($id === '' || strlen($id) > 200) { $reject('bad_id'); continue; }
			if ($hidden && in_array($kind, $hidden, true)) { $reject('hidden'); continue; }

			$payload = null;
			// Verschlüsselte Rudel nehmen keinen Klartext an – auch nicht von einer alten App.
			if ($sealed && ($record['payload'] ?? null) !== null && !is_sealed_payload($record['payload'])) { $reject('not_sealed'); continue; }
			if (array_key_exists('payload', $record) && $record['payload'] !== null) {
				// Ohne maskierte „/“: Base64 ist voll davon, und jedes zählte sonst doppelt gegen die Grenze (L49).
				$payload = json_encode($record['payload'], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
				$limit = match ($kind) {
					'walk' => MAX_PAYLOAD_WALK, 'avatar', 'notes' => MAX_PAYLOAD_AVATAR,
					'doc' => MAX_PAYLOAD_DOC, 'report' => MAX_PAYLOAD_REPORT, default => MAX_PAYLOAD,
				};
				if (!is_string($payload) || strlen($payload) > $limit) { $reject('too_large'); continue; }
			}

			// Wer älter ist, überschreibt nicht. Sonst würde ein Gerät, das lange offline war, beim Wiederauftauchen
			// neuere Änderungen zurückdrehen. Das Gerät erfährt es aber (`stale`) und bekommt die Fassung des Servers mit –
			// früher behielt es still seine eigene, und die Daten liefen dauerhaft auseinander (L01).
			// Gleich alt und gleicher Inhalt ist keine Änderung – sonst lösten zwei Geräte desselben Menschen gegenseitig
			// Mitteilungen aus.
			$read->execute([$packId, $kind, $id]);
			$existing = $read->fetch();
			$read->closeCursor();
			if ($existing !== false && (int) $existing['updated_at'] > $updated) {
				$reject('stale');
				$serverCopy[$kind . "\0" . $id] = [$kind, $id];
				continue;
			}
			if ($existing !== false && (int) $existing['updated_at'] === $updated && same_payload($existing['payload'], $payload)) continue;

			$fresh = $existing === false || $existing['payload'] === null;
			$grow = strlen((string) $payload) - ($existing === false ? 0 : strlen((string) $existing['payload']));
			if ($payload !== null && $grow > 0 && $used + $grow > PACK_QUOTA_BYTES) { $reject('quota'); continue; }

			// Neue Versorgung von Hundesittern: höchstens SITTER_CARE_PER_DAY am Tag, neue Datensätze überhaupt höchstens
			// SITTER_NEW_PER_DAY. Darüber hinaus wird der Eintrag nicht gespeichert, sondern bekommt einen Grabstein – so
			// löscht ihn das Gerät mit dieser Antwort wieder, statt ihn bei jedem Abgleich erneut zu schicken.
			if ($sitter && $payload !== null && $fresh && (
				($kind === 'care' && !rate_ok('sitter_care_' . $packId . '_' . $accountId, SITTER_CARE_PER_DAY, 86400, false))
				|| !rate_ok('sitter_new_' . $packId . '_' . $accountId, SITTER_NEW_PER_DAY, 86400, false))) {
				$write->execute([':pack' => $packId, ':kind' => $kind, ':id' => $id, ':payload' => null,
					':updated' => max($updated, $asked, $existing === false ? 0 : (int) $existing['updated_at']) + 1,
					':rev' => next_rev($pdo, $packId), ':by' => null]);
				$refused++;
				$reject('limit');
				continue;
			}

			$foreign = $existing !== false && $existing['payload'] !== null && (int) $existing['changed_by'] !== $accountId;
			if ($sitter && $foreign && !rate_ok('sitter_' . $packId . '_' . $accountId, SITTER_FOREIGN_PER_HOUR, 3600, false)) {
				// Über dem Stempel, den das Gerät gemeldet hat (auch einem ungekappten) – sonst behielte ein Gerät mit
				// vorgehender Uhr seine abgelehnte Fassung (L42).
				$restore->execute([max($updated, $asked, (int) $existing['updated_at']) + 1, next_rev($pdo, $packId), $packId, $kind, $id]);
				$refused++;
				$reject('limit');
				continue;
			}

			$write->execute([
				':pack' => $packId,
				':kind' => $kind,
				':id' => $id,
				':payload' => $payload,
				':updated' => $updated,
				':rev' => next_rev($pdo, $packId),
				':by' => $accountId,
			]);
			$used += $grow;
			$stored++;
			if ($updated !== $asked) $adjusted[] = ['kind' => $kind, 'id' => $id, 'updatedAt' => $updated];
			// Nur, was der Server ohne Schlüssel weiß: Art, neu oder gelöscht.
			$changes[] = [
				'kind' => $kind,
				// Die Kennung verrät nur, was der Server ohnehin kennt (care: Futter oder Gabe, steht in der Kennung).
				'id' => $id,
				'new' => $fresh,
				'deleted' => $payload === null,
			];
		}
		// Nach dem Umzug: Was noch im Klartext liegt, verschwindet vom Server. Kein Grabstein – der
		// wäre jünger als jede Fassung auf den Geräten und löschte dort Daten, die nur noch nicht
		// verschlüsselt hochgeladen sind. Die Geräte behalten ihre Fassung und laden sie verschlüsselt nach.
		if ($sealed) {
			$pdo->prepare(<<<'SQL'
				DELETE FROM pack_records WHERE pack_id = ? AND payload IS NOT NULL AND payload NOT LIKE '{"e":%'
			SQL)->execute([$packId]);
		}
		$pdo->commit();
	} catch (Throwable $e) {
		$pdo->rollBack();
		throw $e;
	}

	// Im selben Zug zurückgeben, was das Gerät noch nicht kennt – ein
	// Abgleich ist dann eine einzige Runde statt zweier.
	$result = pull($pdo, $packId, $since, $hidden);
	// Dazu die Fassung des Servers für jeden als veraltet abgelehnten Datensatz, auch wenn ihre Revision unter `since` liegt.
	if ($serverCopy) {
		$have = [];
		foreach ($result['records'] as $r) $have[$r['kind'] . "\0" . $r['id']] = true;
		$one = $pdo->prepare('SELECT kind, record_id, payload, updated_at, rev, changed_by, by_gone FROM pack_records WHERE pack_id = ? AND kind = ? AND record_id = ?');
		foreach ($serverCopy as $key => [$kind, $id]) {
			if (isset($have[$key])) continue;
			$one->execute([$packId, $kind, $id]);
			$row = $one->fetch();
			$one->closeCursor();
			if ($row !== false) $result['records'][] = record_out($row);
		}
	}
	$result['stored'] = $stored;
	if ($refused > 0) $result['refused'] = $refused;
	if ($rejected) $result['rejected'] = $rejected;
	if ($adjusted) $result['adjusted'] = $adjusted;
	$result['changes'] = $changes;
	return $result;
}

/** Gleicher Inhalt? Auch wenn die gespeicherte Fassung noch mit maskierten „/“ geschrieben wurde. */
function same_payload(?string $stored, ?string $incoming): bool
{
	if ($stored === $incoming) return true;
	if ($stored === null || $incoming === null) return false;
	return json_encode(json_decode($stored, true), JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES) === $incoming;
}

/* ============================ Leeren ============================ */

/**
 * Löscht alles, was in diesem Rudel liegt.
 *
 * Die Zeilen werden nicht entfernt, sondern zu Grabsteinen: leerer Rumpf,
 * frischer Zeitstempel, neue Revision. Der Unterschied ist der ganze Zweck.
 *
 * Ein einfaches DELETE löschte nur hier. Auf dem Telefon in der Tasche liegen
 * dieselben Termine weiter, und beim nächsten vollständigen Abgleich lädt es
 * sie wieder hoch – der Bestand wäre zurück, ohne dass jemand etwas falsch
 * gemacht hätte. Der Grabstein dagegen reist: Jedes Gerät, das sich noch
 * einmal meldet, räumt mit.
 *
 * Jeder Grabstein bekommt seine eigene Revision. Mit einer gemeinsamen endete eine Seite beim Abholen mitten darin,
 * und die nächste Seite (rev > R) übersprang den Rest – ab 5000 Datensätzen blieben Gelöschte auf den Geräten (L06).
 *
 * Der Zeitstempel liegt in Millisekunden, wie überall im Abgleich – der Client
 * vergleicht ihn mit `Date.now()`. In Sekunden wäre er älter als jeder lokale
 * Eintrag und verlöre gegen ihn.
 */
function wipe(PDO $pdo, int $packId, int $accountId): array
{
	$now = (int) round(microtime(true) * 1000);
	$pdo->beginTransaction();
	try {
		// Was schon ein Grabstein ist, bleibt liegen: Es gibt nichts mehr zu löschen, und ein neuer Stempel schickte alte
		// Löschungen nur erneut durch die Leitung.
		$rows = $pdo->prepare('SELECT kind, record_id FROM pack_records WHERE pack_id = ? AND payload IS NOT NULL ORDER BY rev');
		$rows->execute([$packId]);
		$list = $rows->fetchAll();
		$grave = $pdo->prepare('UPDATE pack_records SET payload = NULL, updated_at = ?, rev = ?, changed_by = ?, by_gone = 0 WHERE pack_id = ? AND kind = ? AND record_id = ?');
		$rev = 0;
		foreach ($list as $r) {
			$rev = next_rev($pdo, $packId);
			$grave->execute([$now, $rev, $accountId, $packId, $r['kind'], $r['record_id']]);
		}
		if ($rev === 0) $rev = next_rev($pdo, $packId);
		$pdo->commit();
	} catch (Throwable $e) {
		$pdo->rollBack();
		throw $e;
	}
	return ['ok' => true, 'rev' => $rev, 'cleared' => count($list)];
}
