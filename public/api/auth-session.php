<?php
declare(strict_types=1);

/**
 * Sitzungen: erkennen, anlegen, beenden.
 *
 * Getrennt vom Endpunkt `auth.php`, damit andere Schnittstellen – etwa der
 * Abgleich – die Sitzung prüfen können, ohne den Anmeldeablauf mitzuladen.
 */

require_once __DIR__ . '/lib-db.php';

const SESSION_COOKIE = 'stella_session';
const SESSION_TTL = 15552000;      // 180 Tage
const SESSION_REFRESH = 604800;    // wöchentlich verlängern (Ablauf und Cookie)
const ACTIVITY_INTERVAL = 900;     // „zuletzt aktiv“ alle 15 Minuten

/** Die Sitzung hinter dem Cookie, oder null. */
function current_session(PDO $pdo): ?array
{
	$secret = (string) ($_COOKIE[SESSION_COOKIE] ?? '');
	if ($secret === '') return null;

	$stmt = $pdo->prepare(<<<'SQL'
		SELECT s.token_hash, s.account_id, s.expires_at, s.last_seen_at, a.email, a.cal_token
		FROM sessions s JOIN accounts a ON a.id = s.account_id
		WHERE s.token_hash = ?
	SQL);
	$stmt->execute([secret_hash($secret)]);
	$row = $stmt->fetch();

	if (!$row || (int) $row['expires_at'] < time()) return null;
	// Jede Anfrage zählt als Aktivität – nicht nur „bin ich angemeldet?“ beim Start der App.
	touch_session($pdo, $row, $secret);
	return $row;
}

function start_session(PDO $pdo, int $accountId): void
{
	$secret = new_secret();
	$now = time();

	$stmt = $pdo->prepare('INSERT INTO sessions (token_hash, account_id, created_at, expires_at, last_seen_at, user_agent) VALUES (?, ?, ?, ?, ?, ?)');
	$stmt->execute([
		secret_hash($secret), $accountId, $now, $now + SESSION_TTL, $now,
		substr((string) ($_SERVER['HTTP_USER_AGENT'] ?? ''), 0, 200),
	]);

	set_session_cookie($secret, $now + SESSION_TTL);
	$pdo->prepare('UPDATE accounts SET last_seen_at = ? WHERE id = ?')->execute([$now, $accountId]);
}

/**
 * Beendet die Sitzung dieses Geräts. Gerätekennungen für Mitteilungen, die unter ihr registriert wurden, gehen mit –
 * sonst zeigte ein abgemeldetes (verkauftes, verliehenes) Telefon weiter alles aus dem Rudel an, bis hin zu „wird
 * vermisst, zuletzt gesehen …“ (SRV-12). `$everywhere`: alle Sitzungen des Kontos.
 */
function end_session(PDO $pdo, bool $everywhere = false): void
{
	$secret = (string) ($_COOKIE[SESSION_COOKIE] ?? '');
	if ($secret !== '') {
		$hash = secret_hash($secret);
		if ($everywhere) {
			$s = $pdo->prepare('SELECT account_id FROM sessions WHERE token_hash = ?');
			$s->execute([$hash]);
			$account = $s->fetchColumn();
			if ($account !== false) {
				$pdo->prepare('DELETE FROM push_devices WHERE account_id = ?')->execute([(int) $account]);
				$pdo->prepare('DELETE FROM sessions WHERE account_id = ?')->execute([(int) $account]);
			}
		}
		$pdo->prepare('DELETE FROM push_devices WHERE session_hash = ?')->execute([$hash]);
		$pdo->prepare('DELETE FROM sessions WHERE token_hash = ?')->execute([$hash]);
	}
	set_session_cookie('', time() - 3600);
}

function set_session_cookie(string $value, int $expires): void
{
	setcookie(SESSION_COOKIE, $value, [
		'expires' => $expires,
		'path' => '/',
		'secure' => is_https(),
		'httponly' => true,
		'samesite' => 'Lax',
	]);
}

/**
 * Hält eine benutzte Sitzung am Leben und hält fest, wann jemand zuletzt aktiv war.
 *
 * „Zuletzt aktiv“ höchstens alle 15 Minuten – genau genug, um im Rudel ein verwaistes Konto zu erkennen, ohne dass
 * jeder Aufruf schreibt. Der Ablauf rückt höchstens wöchentlich nach vorn, und dann bekommt auch das Gerät ein
 * erneuertes Cookie: Sonst liefe das Cookie 180 Tage nach der Anmeldung ab, wie oft die App auch benutzt wurde.
 * `$secret`: das Geheimnis aus dem Cookie (nur dafür, es neu zu setzen).
 */
function touch_session(PDO $pdo, array $session, ?string $secret = null): void
{
	$now = time();
	if ($now - (int) $session['last_seen_at'] >= ACTIVITY_INTERVAL) {
		$pdo->prepare('UPDATE sessions SET last_seen_at = ? WHERE token_hash = ?')->execute([$now, $session['token_hash']]);
		$pdo->prepare('UPDATE accounts SET last_seen_at = ? WHERE id = ?')->execute([$now, (int) $session['account_id']]);
	}
	if ((int) $session['expires_at'] - $now < SESSION_TTL - SESSION_REFRESH) {
		$pdo->prepare('UPDATE sessions SET expires_at = ? WHERE token_hash = ?')->execute([$now + SESSION_TTL, $session['token_hash']]);
		if ($secret !== null && !headers_sent()) set_session_cookie($secret, $now + SESSION_TTL);
	}
}

function is_https(): bool
{
	if (($_SERVER['HTTPS'] ?? '') !== '' && ($_SERVER['HTTPS'] ?? '') !== 'off') return true;
	return ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https';
}
