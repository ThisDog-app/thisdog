<?php
declare(strict_types=1);

/**
 * Datenbank für Konten, Anmeldungen und Sitzungen.
 *
 * Liegt als eigene SQLite-Datei neben dem Webordner – getrennt von der
 * Suchstatistik, damit ein Problem mit der einen nie die andere mitreißt.
 * Das Schema wird beim ersten Zugriff angelegt und bei Bedarf erweitert.
 */

require_once __DIR__ . '/lib.php';

function db(): PDO
{
	static $pdo = null;
	if ($pdo instanceof PDO) return $pdo;

	$path = data_file('app.sqlite');
	$pdo = new PDO('sqlite:' . $path, null, null, [
		PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
		PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
		PDO::ATTR_EMULATE_PREPARES => false,
	]);

	// WAL hält Lesen und Schreiben auseinander; ohne busy_timeout scheitert
	// bei gleichzeitigen Zugriffen sonst sofort einer von beiden.
	$pdo->exec('PRAGMA journal_mode = WAL');
	$pdo->exec('PRAGMA busy_timeout = 4000');
	$pdo->exec('PRAGMA foreign_keys = ON');

	db_migrate($pdo);
	return $pdo;
}

/**
 * Fügt eine Spalte hinzu, wenn sie fehlt. Wiederholbar: Ein abgebrochener Umzug oder eine zurückgesetzte
 * Versionsnummer scheitert nicht an „duplicate column“.
 */
function db_add_column(PDO $pdo, string $table, string $column, string $type): void
{
	$has = array_column($pdo->query("PRAGMA table_info($table)")->fetchAll(PDO::FETCH_ASSOC), 'name');
	if (!in_array($column, $has, true)) $pdo->exec("ALTER TABLE $table ADD COLUMN $column $type");
}

function db_has_table(PDO $pdo, string $table): bool
{
	$s = $pdo->prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?");
	$s->execute([$table]);
	return $s->fetchColumn() !== false;
}

/**
 * Ein Schritt des Umzugs: in einer Schreibtransaktion (BEGIN IMMEDIATE), die Version wird darin noch einmal gelesen.
 * Zwei Anfragen, die zugleich auf eine alte Datenbank treffen, führen den Schritt so genau einmal aus – die zweite
 * wartet und findet ihn erledigt. Bricht ein Schritt ab, bleibt nichts halb liegen; jeder Schritt ist außerdem so
 * geschrieben, dass er auf einer teilweise umgebauten Datenbank (alte Fassungen ohne Transaktion) noch einmal läuft.
 */
function db_step(PDO $pdo, int $version, callable $step): void
{
	$pdo->exec('BEGIN IMMEDIATE');
	try {
		if ((int) $pdo->query('PRAGMA user_version')->fetchColumn() < $version) {
			$step($pdo);
			$pdo->exec('PRAGMA user_version = ' . $version);
		}
		$pdo->exec('COMMIT');
	} catch (Throwable $e) {
		$pdo->exec('ROLLBACK');
		throw $e;
	}
}

function db_migrate(PDO $pdo): void
{
	$version = (int) $pdo->query('PRAGMA user_version')->fetchColumn();
	if ($version >= DB_VERSION) return;

	db_step($pdo, 1, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS accounts (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				email       TEXT    NOT NULL UNIQUE,
				created_at  INTEGER NOT NULL,
				last_seen_at INTEGER,
				cal_token   TEXT    UNIQUE
			);

			CREATE TABLE IF NOT EXISTS login_tokens (
				token_hash  TEXT    PRIMARY KEY,
				account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				created_at  INTEGER NOT NULL,
				expires_at  INTEGER NOT NULL,
				used_at     INTEGER
			);

			CREATE TABLE IF NOT EXISTS sessions (
				token_hash   TEXT    PRIMARY KEY,
				account_id   INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				created_at   INTEGER NOT NULL,
				expires_at   INTEGER NOT NULL,
				last_seen_at INTEGER NOT NULL,
				user_agent   TEXT
			);

			CREATE INDEX IF NOT EXISTS idx_login_tokens_account ON login_tokens(account_id);
			CREATE INDEX IF NOT EXISTS idx_sessions_account ON sessions(account_id);
		SQL);
	});

	// Ein Datensatz je Termin, Messung, Impfung … statt eines Gesamtstands pro Konto: Nur so behalten zwei Geräte,
	// die unabhängig voneinander etwas anlegen, am Ende beide Einträge.
	db_step($pdo, 2, function (PDO $pdo): void {
		// Nach dem Umzug ins Rudel (v9) heißt die Tabelle anders – dann nicht neu anlegen.
		if (db_has_table($pdo, 'records_vor_rudel') || db_has_table($pdo, 'pack_records')) return;
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS records (
				account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				kind        TEXT    NOT NULL,
				record_id   TEXT    NOT NULL,
				payload     TEXT,
				updated_at  INTEGER NOT NULL,
				rev         INTEGER NOT NULL,
				PRIMARY KEY (account_id, kind, record_id)
			);
			CREATE INDEX IF NOT EXISTS idx_records_rev ON records(account_id, rev);
		SQL);
	});

	// Antworten der Kartenabfrage, je Rasterzelle. Parks wandern nicht – einmal geholt, hält der Eintrag wochenlang
	// und erspart dem öffentlichen Overpass-Server eine Anfrage je Besuch.
	db_step($pdo, 3, function (PDO $pdo): void {
		$pdo->exec('CREATE TABLE IF NOT EXISTS places_cache (cell TEXT PRIMARY KEY, payload TEXT NOT NULL, fetched_at INTEGER NOT NULL)');
	});

	// Berechnete Fußwege. Der Schlüssel enthält den gerundeten Start und das Ziel.
	db_step($pdo, 4, function (PDO $pdo): void {
		$pdo->exec('CREATE TABLE IF NOT EXISTS routes_cache (route_key TEXT PRIMARY KEY, payload TEXT NOT NULL, fetched_at INTEGER NOT NULL)');
	});

	// Ein Anmeldelink hilft nur dort, wo er geöffnet wird – und aus einer Mail heraus ist das der Browser, nie die
	// installierte App. Deshalb zusätzlich ein kurzer Code zum Abtippen.
	db_step($pdo, 5, function (PDO $pdo): void {
		db_add_column($pdo, 'login_tokens', 'code_hash', 'TEXT');
		db_add_column($pdo, 'login_tokens', 'tries', 'INTEGER NOT NULL DEFAULT 0');
		db_add_column($pdo, 'login_tokens', 'email', 'TEXT');
		$pdo->exec('CREATE INDEX IF NOT EXISTS idx_login_tokens_email ON login_tokens(email)');
	});

	// Wo die Anmeldung begann: in der installierten App oder im Browser (siehe auth.php).
	db_step($pdo, 6, function (PDO $pdo): void {
		db_add_column($pdo, 'login_tokens', 'from_app', 'INTEGER NOT NULL DEFAULT 0');
		db_add_column($pdo, 'login_tokens', 'mark', 'TEXT');
	});

	// Drei Angaben für die Übersicht: `region` und `platform` beim ersten Anmelden, `cal_fetched_at` zeigt, ob ein
	// Kalenderabo wirklich benutzt wird.
	db_step($pdo, 7, function (PDO $pdo): void {
		db_add_column($pdo, 'accounts', 'region', 'TEXT');
		db_add_column($pdo, 'accounts', 'platform', 'TEXT');
		db_add_column($pdo, 'accounts', 'cal_fetched_at', 'INTEGER');
	});

	// Lag im anfordernden Browser schon ein Hund? Davon hängt ab, ob ein Klick im falschen Browser eine Warnung wert ist.
	db_step($pdo, 8, function (PDO $pdo): void {
		db_add_column($pdo, 'login_tokens', 'had_data', 'INTEGER NOT NULL DEFAULT 0');
	});

	// Das Rudel: Die Daten gehören einem Hund, nicht einem Konto. Jedes bestehende Konto bekommt sein eigenes Rudel,
	// seine Datensätze ziehen dorthin um. `changed_by` hält fest, wer einen Datensatz zuletzt geändert hat.
	db_step($pdo, 9, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS packs (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				created_at  INTEGER NOT NULL,
				created_by  INTEGER REFERENCES accounts(id) ON DELETE SET NULL
			);

			CREATE TABLE IF NOT EXISTS pack_members (
				pack_id      INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				account_id   INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				display_name TEXT,
				joined_at    INTEGER NOT NULL,
				PRIMARY KEY (pack_id, account_id)
			);
			CREATE INDEX IF NOT EXISTS idx_pack_members_account ON pack_members(account_id);

			CREATE TABLE IF NOT EXISTS pack_invites (
				token_hash  TEXT    PRIMARY KEY,
				pack_id     INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				created_by  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				created_at  INTEGER NOT NULL,
				expires_at  INTEGER NOT NULL,
				used_at     INTEGER,
				used_by     INTEGER REFERENCES accounts(id) ON DELETE SET NULL
			);

			CREATE TABLE IF NOT EXISTS pack_records (
				pack_id     INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				kind        TEXT    NOT NULL,
				record_id   TEXT    NOT NULL,
				payload     TEXT,
				updated_at  INTEGER NOT NULL,
				rev         INTEGER NOT NULL,
				changed_by  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				PRIMARY KEY (pack_id, kind, record_id)
			);
			CREATE INDEX IF NOT EXISTS idx_pack_records_rev ON pack_records(pack_id, rev);

			-- Geräte, die eine Mitteilung bekommen, wenn im Rudel etwas geändert wird.
			CREATE TABLE IF NOT EXISTS push_devices (
				token        TEXT    PRIMARY KEY,
				account_id   INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				platform     TEXT    NOT NULL,
				environment  TEXT    NOT NULL,
				created_at   INTEGER NOT NULL,
				last_seen_at INTEGER NOT NULL
			);
			CREATE INDEX IF NOT EXISTS idx_push_devices_account ON push_devices(account_id);
		SQL);

		if (!db_has_table($pdo, 'records')) return;
		$now = time();
		$accounts = $pdo->query('SELECT id, created_at FROM accounts ORDER BY id')->fetchAll(PDO::FETCH_ASSOC);
		$newPack = $pdo->prepare('INSERT INTO packs (created_at, created_by) VALUES (?, ?)');
		$member = $pdo->prepare('INSERT INTO pack_members (pack_id, account_id, joined_at) VALUES (?, ?, ?)');
		$hasPack = $pdo->prepare('SELECT 1 FROM pack_members WHERE account_id = ?');
		$move = $pdo->prepare(<<<'SQL'
			INSERT OR IGNORE INTO pack_records (pack_id, kind, record_id, payload, updated_at, rev, changed_by)
			SELECT ?, kind, record_id, payload, updated_at, rev, account_id FROM records WHERE account_id = ?
		SQL);
		foreach ($accounts as $a) {
			$hasPack->execute([(int) $a['id']]);
			if ($hasPack->fetchColumn() !== false) continue;
			$newPack->execute([(int) $a['created_at'] ?: $now, (int) $a['id']]);
			$packId = (int) $pdo->lastInsertId();
			$member->execute([$packId, (int) $a['id'], (int) $a['created_at'] ?: $now]);
			$move->execute([$packId, (int) $a['id']]);
		}
		// Die alte Tabelle bleibt als Sicherung liegen, bis das Rudel sich bewährt hat.
		if (!db_has_table($pdo, 'records_vor_rudel')) $pdo->exec('ALTER TABLE records RENAME TO records_vor_rudel');
	});

	// Der Notfallpass: eine Seite je Rudel (Hund), erreichbar über einen zufälligen Schlüssel im QR-Code.
	db_step($pdo, 10, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS emergency_cards (
				pack_id      INTEGER PRIMARY KEY REFERENCES packs(id) ON DELETE CASCADE,
				token        TEXT NOT NULL UNIQUE,
				payload      TEXT NOT NULL,
				photo        TEXT,
				updated_at   INTEGER NOT NULL,
				views        INTEGER NOT NULL DEFAULT 0,
				last_view_at INTEGER,
				notified_at  INTEGER
			);
		SQL);
	});

	// Ende-zu-Ende-Verschlüsselung und Hundefreunde. `sealed_at`: Ab diesem Zeitpunkt nimmt das Rudel nur noch
	// verschlüsselte Datensätze an. Die alte Sicherung aus der Zeit vor dem Rudel liegt im Klartext und verschwindet.
	db_step($pdo, 11, function (PDO $pdo): void {
		db_add_column($pdo, 'packs', 'sealed_at', 'INTEGER');
		db_add_column($pdo, 'packs', 'rev', 'INTEGER');
		$pdo->exec('UPDATE packs SET rev = (SELECT MAX(rev) FROM pack_records WHERE pack_id = packs.id) WHERE rev IS NULL');
		$pdo->exec('DROP TABLE IF EXISTS records_vor_rudel');
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS friend_invites (
				secret      TEXT PRIMARY KEY,
				pack_id     INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				created_by  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				created_at  INTEGER NOT NULL,
				expires_at  INTEGER NOT NULL,
				used_at     INTEGER
			);
			CREATE TABLE IF NOT EXISTS friendships (
				pack_a      INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				pack_b      INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				invite      TEXT NOT NULL,
				created_at  INTEGER NOT NULL,
				PRIMARY KEY (pack_a, pack_b),
				CHECK (pack_a < pack_b)
			);
			CREATE TABLE IF NOT EXISTS friend_blobs (
				from_pack   INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				to_pack     INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				kind        TEXT NOT NULL,
				blob        TEXT NOT NULL,
				started_at  INTEGER,
				updated_at  INTEGER NOT NULL,
				PRIMARY KEY (from_pack, to_pack, kind)
			);
			CREATE TABLE IF NOT EXISTS nearby_notices (
				from_pack   INTEGER NOT NULL,
				to_pack     INTEGER NOT NULL,
				started_at  INTEGER NOT NULL,
				PRIMARY KEY (from_pack, to_pack, started_at)
			);
		SQL);
	});

	// Eigene Ziele für die Gassirunde, neben dem OpenStreetMap-Auszug in places.sqlite. `replaces` blendet einen Ort
	// des Auszugs aus (OSM-Kennung wie „way/123“) – mit Namen ersetzt ihn dieser Eintrag, ohne Namen fällt er nur weg.
	db_step($pdo, 12, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS own_places (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				name        TEXT NOT NULL DEFAULT '',
				kind        TEXT NOT NULL DEFAULT 'dog_park',
				lat         REAL NOT NULL,
				lon         REAL NOT NULL,
				off_leash   INTEGER NOT NULL DEFAULT 0,
				fenced      INTEGER NOT NULL DEFAULT 0,
				replaces    TEXT,
				note        TEXT NOT NULL DEFAULT '',
				created_by  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				created_at  INTEGER NOT NULL
			);
			CREATE INDEX IF NOT EXISTS own_places_pos ON own_places(lat, lon);
		SQL);
	});

	// Bewertungen von Orten: eine Stimme je Konto, Ort und Merkmal, dazu welche Hunde man dort meist trifft, und
	// Meldungen. `own_places.by_user`: von Nutzer:innen eingetragen (sonst über admin-orte.php).
	db_step($pdo, 13, function (PDO $pdo): void {
		db_add_column($pdo, 'own_places', 'by_user', 'INTEGER NOT NULL DEFAULT 0');
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS place_votes (
				place_id    TEXT NOT NULL,
				account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				key         TEXT NOT NULL,
				value       INTEGER NOT NULL,
				updated_at  INTEGER NOT NULL,
				PRIMARY KEY (place_id, account_id, key)
			);
			CREATE TABLE IF NOT EXISTS place_sizes (
				place_id    TEXT NOT NULL,
				account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				small       INTEGER NOT NULL DEFAULT 0,
				medium      INTEGER NOT NULL DEFAULT 0,
				large       INTEGER NOT NULL DEFAULT 0,
				updated_at  INTEGER NOT NULL,
				PRIMARY KEY (place_id, account_id)
			);
			CREATE TABLE IF NOT EXISTS place_reports (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				place_id    TEXT NOT NULL,
				account_id  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				reason      TEXT NOT NULL,
				created_at  INTEGER NOT NULL,
				resolved_at INTEGER
			);
		SQL);
	});

	// Durchgesehen: Orte, die Nutzer:innen eingetragen haben, verschwinden nach dem Ansehen aus der Liste „Neu von Nutzer:innen“.
	db_step($pdo, 14, function (PDO $pdo): void {
		db_add_column($pdo, 'own_places', 'reviewed_at', 'INTEGER');
	});

	// Fotos von Orten, Prüfungen vor Ort durch Erkunder:innen und wer Erkunder:in ist. Fotos liegen außerhalb des Webordners.
	db_step($pdo, 15, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS place_photos (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				place_id    TEXT NOT NULL,
				account_id  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				check_id    INTEGER,
				file        TEXT NOT NULL,
				width       INTEGER NOT NULL,
				height      INTEGER NOT NULL,
				label       TEXT NOT NULL DEFAULT '',
				status      TEXT NOT NULL DEFAULT 'pending',
				created_at  INTEGER NOT NULL,
				reviewed_at INTEGER
			);
			CREATE INDEX IF NOT EXISTS place_photos_place ON place_photos(place_id, status);
			CREATE TABLE IF NOT EXISTS place_checks (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				place_id    TEXT NOT NULL,
				account_id  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				answers     TEXT NOT NULL,
				lat         REAL,
				lon         REAL,
				distance_m  INTEGER,
				checked_at  INTEGER NOT NULL,
				status      TEXT NOT NULL DEFAULT 'pending',
				created_at  INTEGER NOT NULL,
				reviewed_at INTEGER
			);
			CREATE INDEX IF NOT EXISTS place_checks_place ON place_checks(place_id, status);
			CREATE TABLE IF NOT EXISTS scouts (
				account_id  INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
				created_at  INTEGER NOT NULL
			);
		SQL);
	});

	// Fotos und Prüfungen erscheinen sofort; ein gemeldetes Foto ist bis zu seiner Entscheidung verborgen.
	db_step($pdo, 16, function (PDO $pdo): void {
		db_add_column($pdo, 'place_photos', 'report_reason', 'TEXT');
		db_add_column($pdo, 'place_photos', 'reported_at', 'INTEGER');
		$pdo->exec("UPDATE place_photos SET status = 'ok' WHERE status = 'pending'");
		$pdo->exec("UPDATE place_checks SET status = 'ok' WHERE status = 'pending'");
	});

	// Anfragen an den Support (aus der App oder über thisdog.app/support), Nummer „T-0001“.
	db_step($pdo, 17, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS support_requests (
				id          INTEGER PRIMARY KEY AUTOINCREMENT,
				number      TEXT,
				kind        TEXT NOT NULL,
				email       TEXT NOT NULL,
				text        TEXT NOT NULL,
				device_code TEXT NOT NULL DEFAULT '',
				device      TEXT NOT NULL DEFAULT '',
				account_id  INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
				via         TEXT NOT NULL,
				status      TEXT NOT NULL DEFAULT 'neu',
				note        TEXT NOT NULL DEFAULT '',
				created_at  INTEGER NOT NULL,
				done_at     INTEGER
			);
		SQL);
	});

	// Konten ohne E-Mail. SQLite kann NOT NULL nicht nachträglich entfernen, deshalb wird die Tabelle neu angelegt
	// (Verfahren laut sqlite.org: Fremdschlüssel aus – das geht nur außerhalb einer Transaktion –, sonst räumte
	// DROP TABLE alle Mitgliedschaften und Sitzungen mit ab).
	if ((int) $pdo->query('PRAGMA user_version')->fetchColumn() < 18) {
		$pdo->exec('PRAGMA foreign_keys = OFF');
		try {
			db_step($pdo, 18, function (PDO $pdo): void {
				$notNull = array_column(array_filter($pdo->query('PRAGMA table_info(accounts)')->fetchAll(PDO::FETCH_ASSOC),
					fn($c) => $c['name'] === 'email'), 'notnull');
				if (($notNull[0] ?? 0) == 0) return;   // schon umgebaut
				$pdo->exec(<<<'SQL'
					DROP TABLE IF EXISTS accounts_neu;
					CREATE TABLE accounts_neu (
						id             INTEGER PRIMARY KEY AUTOINCREMENT,
						email          TEXT    UNIQUE,
						created_at     INTEGER NOT NULL,
						last_seen_at   INTEGER,
						cal_token      TEXT    UNIQUE,
						region         TEXT,
						platform       TEXT,
						cal_fetched_at INTEGER
					);
					INSERT INTO accounts_neu (id, email, created_at, last_seen_at, cal_token, region, platform, cal_fetched_at)
						SELECT id, email, created_at, last_seen_at, cal_token, region, platform, cal_fetched_at FROM accounts;
					DROP TABLE accounts;
					ALTER TABLE accounts_neu RENAME TO accounts;
				SQL);
				if ($pdo->query('PRAGMA foreign_key_check')->fetch() !== false) throw new RuntimeException('Fremdschlüssel nach Umbau von accounts verletzt');
			});
		} finally {
			$pdo->exec('PRAGMA foreign_keys = ON');
		}
	}

	// Rollen im Rudel: Besitzer:in und Hundesitter:in. Wer schon dabei ist, ist Besitzer:in. Dazu je Mitglied, welche
	// Mitteilungen es bekommen darf (legen Besitzer:innen fest) und welche es will (legt es selbst fest).
	db_step($pdo, 19, function (PDO $pdo): void {
		db_add_column($pdo, 'pack_members', 'role', "TEXT NOT NULL DEFAULT 'owner'");
		db_add_column($pdo, 'pack_members', 'notify_allowed', 'TEXT');
		db_add_column($pdo, 'pack_members', 'notify_wanted', 'TEXT');
		db_add_column($pdo, 'pack_invites', 'role', "TEXT NOT NULL DEFAULT 'owner'");
	});

	// Wer den Schlüssel anlegen durfte: Dieses Konto darf es nach einem Absturz sofort wieder, andere erst später.
	db_step($pdo, 20, function (PDO $pdo): void {
		db_add_column($pdo, 'packs', 'sealed_by', 'INTEGER');
	});

	// Wer ohne E-Mail einen Ort einträgt, sieht ihn sofort; alle anderen erst nach dem Ansehen. Gemeldete Fotos: wer
	// gemeldet hat, damit eine einzelne anonyme Meldung nicht reicht.
	db_step($pdo, 21, function (PDO $pdo): void {
		db_add_column($pdo, 'own_places', 'hidden', 'INTEGER NOT NULL DEFAULT 0');
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS place_photo_reports (
				photo_id    INTEGER NOT NULL,
				account_id  INTEGER NOT NULL,
				created_at  INTEGER NOT NULL,
				PRIMARY KEY (photo_id, account_id)
			);
		SQL);
	});

	// Partnerplätze: Je Gegend kann ein Betrieb einen Platz oben in den Adressen kaufen (partner.php, Stripe).
	db_step($pdo, 22, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS sponsors (
				id              INTEGER PRIMARY KEY AUTOINCREMENT,
				tile            TEXT NOT NULL,
				place_id        TEXT NOT NULL,
				kind            TEXT NOT NULL,
				name            TEXT NOT NULL,
				lat             REAL NOT NULL,
				lon             REAL NOT NULL,
				street          TEXT,
				city            TEXT,
				phone           TEXT,
				website         TEXT,
				hours           TEXT,
				text            TEXT NOT NULL DEFAULT '',
				advertiser      TEXT NOT NULL,
				email           TEXT NOT NULL,
				status          TEXT NOT NULL DEFAULT 'pending',
				checkout_id     TEXT,
				customer_id     TEXT,
				subscription_id TEXT,
				paid_until      INTEGER,
				cancels_at      INTEGER,
				manage_hash     TEXT,
				created_at      INTEGER NOT NULL,
				updated_at      INTEGER NOT NULL
			);
			CREATE INDEX IF NOT EXISTS sponsors_tile ON sponsors(tile, status);
			CREATE INDEX IF NOT EXISTS sponsors_sub ON sponsors(subscription_id);
			CREATE TABLE IF NOT EXISTS sponsor_stats (
				sponsor_id  INTEGER NOT NULL,
				day         TEXT NOT NULL,
				views       INTEGER NOT NULL DEFAULT 0,
				taps        INTEGER NOT NULL DEFAULT 0,
				PRIMARY KEY (sponsor_id, day)
			);
		SQL);
	});

	// Mehrere Hunde je Konto: Verwaiste Rudel aus der Zeit, als Beitreten alle Daten ins neue Rudel zog, verschwinden –
	// nur dieses eine Konto darin, das Konto ist in einem anderen Rudel mit anderen, und jeder Datensatz (außer Schlüsseln
	// von Hundefreundschaften) liegt mit derselben Kennung auch dort. Rudel mit Notfallpass bleiben.
	// Vorher eine Sicherung der ganzen Datenbank (VACUUM INTO geht nur außerhalb einer Transaktion): Die Auswahl ist eine
	// Faustregel, und gelöschte Rudel kämen sonst nicht zurück.
	if ((int) $pdo->query('PRAGMA user_version')->fetchColumn() < 23
		&& (int) $pdo->query('SELECT COUNT(*) FROM packs')->fetchColumn() > 0) {
		db_backup($pdo, 'vor-v23');
	}
	db_step($pdo, 23, function (PDO $pdo): void {
		$single = $pdo->query('SELECT pack_id, MIN(account_id) AS account_id FROM pack_members GROUP BY pack_id HAVING COUNT(*) = 1')->fetchAll(PDO::FETCH_ASSOC);
		$shared = $pdo->prepare(<<<'SQL'
			SELECT COUNT(*) FROM pack_members m
			WHERE m.account_id = ? AND m.pack_id != ? AND (SELECT COUNT(*) FROM pack_members o WHERE o.pack_id = m.pack_id) > 1
		SQL);
		$card = $pdo->prepare('SELECT COUNT(*) FROM emergency_cards WHERE pack_id = ?');
		$missing = $pdo->prepare(<<<'SQL'
			SELECT COUNT(*) FROM pack_records r
			WHERE r.pack_id = ? AND r.payload IS NOT NULL AND r.kind != 'friendkey'
			  AND NOT EXISTS (
				SELECT 1 FROM pack_records q JOIN pack_members m ON m.pack_id = q.pack_id AND m.account_id = ?
				WHERE q.pack_id != r.pack_id AND q.kind = r.kind AND q.record_id = r.record_id
			  )
		SQL);
		$drop = $pdo->prepare('DELETE FROM packs WHERE id = ?');
		foreach ($single as $row) {
			$packId = (int) $row['pack_id'];
			$accountId = (int) $row['account_id'];
			$shared->execute([$accountId, $packId]);
			if ((int) $shared->fetchColumn() === 0) continue;
			$card->execute([$packId]);
			if ((int) $card->fetchColumn() > 0) continue;
			$missing->execute([$packId, $accountId]);
			if ((int) $missing->fetchColumn() > 0) continue;
			$drop->execute([$packId]);
		}
	});

	// Alltag mit Hundesitter: Betreuungszeitraum je Mitglied und was Hundesitter im Rudel sehen.
	db_step($pdo, 24, function (PDO $pdo): void {
		db_add_column($pdo, 'pack_members', 'access_from', 'TEXT');
		db_add_column($pdo, 'pack_members', 'access_until', 'TEXT');
		db_add_column($pdo, 'pack_invites', 'access_from', 'TEXT');
		db_add_column($pdo, 'pack_invites', 'access_until', 'TEXT');
		db_add_column($pdo, 'packs', 'sitter_scope', "TEXT NOT NULL DEFAULT 'all'");
	});

	// Kurze Einladungslinks (thisdog.app/rudel/#<Geheimnis>): verschlüsselter Schlüssel beim Server.
	db_step($pdo, 25, function (PDO $pdo): void {
		db_add_column($pdo, 'pack_invites', 'sealed_key', 'TEXT');
		db_add_column($pdo, 'friend_invites', 'sealed_key', 'TEXT');
	});

	// Aus dem Audit vom 14.11.2026:
	// - pack_bans: Wer aus einem Rudel entfernt wurde, kommt mit keinem älteren Link wieder hinein (SRV-02).
	// - pack_records.by_gone: Der Autor hat sein Konto gelöscht (changed_by wird dabei NULL – das lasen die Apps als „ich“).
	// - push_devices.session_hash: unter welcher Sitzung ein Gerät registriert wurde; Abmelden trägt es aus (SRV-12).
	// - Freundes-Einladungen nur noch als Hash (SRV-33).
	// - Jeder Datensatz bekommt eine eigene Revision: „Alles löschen“ gab früher allen Grabsteinen dieselbe, und über
	//   eine Seitengrenze hinweg gingen Löschungen verloren (L06).
	db_step($pdo, 26, function (PDO $pdo): void {
		$pdo->exec(<<<'SQL'
			CREATE TABLE IF NOT EXISTS pack_bans (
				pack_id     INTEGER NOT NULL REFERENCES packs(id) ON DELETE CASCADE,
				account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
				banned_at   INTEGER NOT NULL,
				PRIMARY KEY (pack_id, account_id)
			);
		SQL);
		db_add_column($pdo, 'pack_records', 'by_gone', 'INTEGER NOT NULL DEFAULT 0');
		db_add_column($pdo, 'push_devices', 'session_hash', 'TEXT');
		// Abbrechen einer offenen Partner-Kasse nur mit dem Geheimnis aus dem Rücksprung von Stripe (SRV-07).
		db_add_column($pdo, 'sponsors', 'cancel_hash', 'TEXT');
		$fi = $pdo->query("SELECT secret FROM friend_invites")->fetchAll(PDO::FETCH_COLUMN);
		$hash = $pdo->prepare('UPDATE OR IGNORE friend_invites SET secret = ? WHERE secret = ?');
		foreach ($fi as $secret) {
			if (preg_match('/^[0-9a-f]{64}$/', (string) $secret)) continue;
			$hash->execute([secret_hash('freund:' . $secret), $secret]);
		}
		db_unique_revs($pdo);
	});
}

/** Aktuelle Fassung des Schemas; db_migrate tut nichts, wenn die Datenbank schon so weit ist. */
const DB_VERSION = 26;

/**
 * Gibt Datensätzen, die sich eine Revision teilen, je eine eigene (fortlaufend über dem bisherigen Stand des Rudels).
 * Geräte holen sie dadurch noch einmal – unschädlich, die Stempel sind dieselben.
 */
function db_unique_revs(PDO $pdo): void
{
	$dupes = $pdo->query('SELECT pack_id, rev FROM pack_records GROUP BY pack_id, rev HAVING COUNT(*) > 1')->fetchAll(PDO::FETCH_ASSOC);
	if (!$dupes) return;
	$rows = $pdo->prepare('SELECT kind, record_id FROM pack_records WHERE pack_id = ? AND rev = ?');
	$max = $pdo->prepare('SELECT MAX(COALESCE((SELECT MAX(rev) FROM pack_records WHERE pack_id = ?), 0), COALESCE(rev, 0)) FROM packs WHERE id = ?');
	$set = $pdo->prepare('UPDATE pack_records SET rev = ? WHERE pack_id = ? AND kind = ? AND record_id = ?');
	$top = $pdo->prepare('UPDATE packs SET rev = ? WHERE id = ?');
	foreach ($dupes as $d) {
		$pack = (int) $d['pack_id'];
		$max->execute([$pack, $pack]);
		$next = (int) $max->fetchColumn();
		$rows->execute([$pack, (int) $d['rev']]);
		foreach ($rows->fetchAll(PDO::FETCH_ASSOC) as $r) $set->execute([++$next, $pack, $r['kind'], $r['record_id']]);
		$top->execute([$next, $pack]);
	}
}

/** Eine in sich geschlossene Kopie der Datenbank neben ihr (`app-<anlass>-<zeit>.sqlite`). Fehler bremsen nichts. */
function db_backup(PDO $pdo, string $reason): void
{
	try {
		$target = data_dir() . '/app-' . $reason . '-' . date('Ymd-His') . '.sqlite';
		$pdo->prepare('VACUUM INTO ?')->execute([$target]);
		@chmod($target, 0640);
	} catch (Throwable $e) {
		error_log('[stella] Sicherung vor dem Umzug fehlgeschlagen: ' . $e->getMessage());
	}
}

/**
 * Räumt abgelaufene Token und Sitzungen weg.
 *
 * Kein eigener Cron: Ein Bruchteil der Anfragen erledigt es nebenbei, das
 * genügt bei dieser Größenordnung und braucht keine Serverkonfiguration.
 */
function db_gc(PDO $pdo, int $chance = 20): void
{
	if (random_int(1, $chance) !== 1) return;
	$now = time();
	$pdo->prepare('DELETE FROM login_tokens WHERE expires_at < ? OR used_at IS NOT NULL AND used_at < ?')
		->execute([$now, $now - 86400]);
	$pdo->prepare('DELETE FROM sessions WHERE expires_at < ?')->execute([$now]);
	// Standorte aus Runden, die nie beendet wurden (App beendet, kein Netz), und alte Einladungen.
	$pdo->prepare("DELETE FROM friend_blobs WHERE kind = 'pos' AND updated_at < ?")->execute([$now - 3600]);
	// Erledigte Anfragen nach zwei Jahren löschen, liegengebliebene nach drei.
	$pdo->prepare("DELETE FROM support_requests WHERE status = 'erledigt' AND done_at < ?")->execute([$now - 730 * 86400]);
	$pdo->prepare('DELETE FROM support_requests WHERE created_at < ?')->execute([$now - 1095 * 86400]);
	// Abgelaufene Einladungen ins Rudel braucht nach einem Monat niemand mehr (vorher erklären sie noch „abgelaufen“).
	$pdo->prepare('DELETE FROM pack_invites WHERE expires_at < ?')->execute([$now - 30 * 86400]);
	// Konten, die nie benutzt wurden: angefordert, aber der Code kam nie an (oder es war eine fremde Adresse), oder ein
	// Gerätekonto, dessen Sitzung abgelaufen ist und das in keinem Rudel mehr ist. Sie halten sonst Adressen fest und
	// füllen die Tabelle (SRV-20, SRV-34).
	$pdo->prepare(<<<'SQL'
		DELETE FROM accounts WHERE created_at < ? AND last_seen_at IS NULL
		  AND NOT EXISTS (SELECT 1 FROM sessions s WHERE s.account_id = accounts.id)
		  AND NOT EXISTS (SELECT 1 FROM login_tokens t WHERE t.account_id = accounts.id AND t.expires_at > ?)
		  AND NOT EXISTS (SELECT 1 FROM pack_members m WHERE m.account_id = accounts.id)
	SQL)->execute([$now - 86400, $now]);
	$pdo->prepare(<<<'SQL'
		DELETE FROM accounts WHERE email IS NULL AND created_at < ?
		  AND NOT EXISTS (SELECT 1 FROM sessions s WHERE s.account_id = accounts.id)
		  AND NOT EXISTS (SELECT 1 FROM pack_members m WHERE m.account_id = accounts.id)
	SQL)->execute([$now - 30 * 86400]);
	// Check-ins sehen befreundete Rudel drei Stunden lang; danach braucht sie niemand mehr.
	$pdo->prepare("DELETE FROM friend_blobs WHERE kind = 'checkin' AND updated_at < ?")->execute([$now - 3 * 3600]);
	$pdo->prepare('DELETE FROM friend_invites WHERE expires_at < ?')->execute([$now - 86400]);
	$pdo->prepare('DELETE FROM nearby_notices WHERE started_at < ?')->execute([$now - 7 * 86400]);
	// Fotos von Orten, die nach 90 Tagen noch niemand angesehen hat: Datei und Eintrag weg (SRV-24).
	$old = $pdo->prepare("SELECT file FROM place_photos WHERE status = 'pending' AND created_at < ?");
	$old->execute([$now - 90 * 86400]);
	foreach ($old->fetchAll(PDO::FETCH_COLUMN) as $f) {
		@unlink(data_dir() . '/fotos/' . basename((string) $f));
		@unlink(data_dir() . '/fotos/' . basename((string) $f) . '.klein.webp');
	}
	$pdo->prepare("DELETE FROM place_photos WHERE status = 'pending' AND created_at < ?")->execute([$now - 90 * 86400]);
}

/* ============================ Geheimnisse ============================ */

/** Zufälliges Geheimnis in URL-tauglicher Schreibweise. */
function new_secret(int $bytes = 32): string
{
	return rtrim(strtr(base64_encode(random_bytes($bytes)), '+/', '-_'), '=');
}

/**
 * In der Datenbank steht nur der Hash.
 *
 * Wer die Datei in die Hände bekommt, hält damit keine gültigen Anmeldelinks
 * oder Sitzungen. SHA-256 genügt: Das Geheimnis ist bereits 256 Bit stark,
 * hier ist nichts zu raten, was ein langsames Verfahren bremsen müsste.
 */
function secret_hash(string $secret): string
{
	return hash('sha256', $secret);
}

/* ============================ Konten ============================ */

/**
 * Prüft eine E-Mail-Adresse und bringt sie auf eine einheitliche Form.
 * Gibt null zurück, wenn sie nicht brauchbar ist.
 */
function clean_email(string $raw): ?string
{
	$email = trim($raw);
	if ($email === '' || strlen($email) > 254) return null;

	// Ganz kleingeschrieben: Der lokale Teil ist laut Norm zwar unterscheidend, aber kein Postfach, das wir kennen, macht
	// davon Gebrauch – und „Anna@…“ neben „anna@…“ wären sonst zwei Konten (der Admin-Vergleich war schon klein).
	if (!str_contains($email, '@')) return null;
	$email = strtolower($email);

	return filter_var($email, FILTER_VALIDATE_EMAIL) ? $email : null;
}

function find_account(PDO $pdo, string $email): ?array
{
	// Ältere Konten können noch groß geschrieben stehen; das zuletzt benutzte gewinnt.
	$stmt = $pdo->prepare('SELECT * FROM accounts WHERE email = ? OR lower(email) = ? ORDER BY email = ? DESC, last_seen_at DESC LIMIT 1');
	$stmt->execute([$email, strtolower($email), $email]);
	$row = $stmt->fetch();
	return $row ?: null;
}

/** Ein Konto ohne E-Mail – für alle, die per Einladung oder einfach so ins Rudel kommen. */
function create_device_account(PDO $pdo): int
{
	$pdo->prepare('INSERT INTO accounts (email, created_at, cal_token) VALUES (NULL, ?, ?)')->execute([time(), new_secret(18)]);
	return (int) $pdo->lastInsertId();
}

function create_account(PDO $pdo, string $email): array
{
	$stmt = $pdo->prepare('INSERT INTO accounts (email, created_at, cal_token) VALUES (?, ?, ?)');
	$stmt->execute([$email, time(), new_secret(18)]);
	$account = find_account($pdo, $email);
	if ($account === null) throw new RuntimeException('Konto konnte nicht angelegt werden');
	return $account;
}
