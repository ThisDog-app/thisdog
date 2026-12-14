<?php
declare(strict_types=1);

/**
 * Ein Foto eines Ortes: GET ?id=<Foto>[&klein=1]. Gemeldete Fotos sieht bis zur Entscheidung nur der Betreiber
 * (admin-orte.php) und wer sie hochgeladen hat.
 */

require_once __DIR__ . '/lib.php';
require_once __DIR__ . '/lib-db.php';
require_once __DIR__ . '/lib-places.php';
require_once __DIR__ . '/lib-admin.php';

$pdo = db();
$q = $pdo->prepare('SELECT * FROM place_photos WHERE id = ?');
$q->execute([(int) ($_GET['id'] ?? 0)]);
$f = $q->fetch();
$session = current_session($pdo);
$me = $session ? (int) $session['account_id'] : null;
$admin = $session && in_array(strtolower((string) $session['email']), admin_emails(), true);
if (!$f || ($f['status'] !== 'ok' && !$admin && $me !== (int) $f['account_id'])) { http_response_code(404); exit; }
$path = photo_dir() . '/' . basename($f['file']);
if (!is_file($path)) { http_response_code(404); exit; }

header('Content-Type: image/webp');
// Einen Tag, nicht 30 Tage „immutable“: Ein gemeldetes Foto (etwa mit erkennbarer Person) verschwindet sonst nicht aus
// Browser- und Proxy-Zwischenspeichern, auch wenn der Server es längst verbirgt (SRV-25).
header('Cache-Control: ' . ($f['status'] === 'ok' ? 'public, max-age=86400' : 'private, no-store'));
header('X-Content-Type-Options: nosniff');
if (!empty($_GET['klein'])) {
	// Die kleine Fassung einmal rechnen und neben das Original legen – früher skalierte jeder Aufruf neu (SRV-23).
	$small = $path . '.klein.webp';
	if (!is_file($small)) {
		$src = imagecreatefromwebp($path);
		$k = 480 / max(imagesx($src), imagesy($src));
		$dst = imagescale($src, (int) round(imagesx($src) * $k), (int) round(imagesy($src) * $k));
		$tmp = $small . '.' . bin2hex(random_bytes(4));
		if (imagewebp($dst, $tmp, 72)) @rename($tmp, $small); else @unlink($tmp);
	}
	if (is_file($small)) { readfile($small); exit; }
	http_response_code(500);
	exit;
}
readfile($path);
