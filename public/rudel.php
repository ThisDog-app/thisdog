<?php
declare(strict_types=1);

/**
 * Die Seite hinter einem Einladungslink: kurz thisdog.app/rudel/#<Geheimnis>, früher thisdog.app/rudel/<Geheimnis>#k=…
 *
 * Ist ThisDog installiert, öffnet iOS den Link in der App, und diese Seite
 * erscheint gar nicht. Sonst sagt sie, was zu tun ist. Sie verrät nichts über
 * das Rudel – kein Hundename, keine Mitglieder: Wer den Link nur abgefangen
 * hat, soll nicht erfahren, wessen Hund dahintersteht.
 */
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('Referrer-Policy: no-referrer');
// Tiefenverteidigung gegen eingeschleustes Skript: nur Eigenes, keine fremden Rahmen, Formulare nur hierher (SRV-31).
header("Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'");
$secret = preg_match('/^[A-Za-z0-9_-]{20,64}$/', (string) ($_GET['t'] ?? '')) ? (string) $_GET['t'] : '';
?>
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<!-- Vorschau in Messengern: für alle Einladungen dasselbe Bild (website/src/og-einladung.html). Der Server kennt den
     Hund nicht – das persönliche Bild mit dem eigenen Hund schickt die App beim Teilen selbst mit. -->
<meta property="og:type" content="website">
<meta property="og:site_name" content="ThisDog">
<meta property="og:locale" content="de_DE">
<meta property="og:url" content="https://thisdog.app/rudel/">
<meta property="og:title" content="Komm in unser Rudel bei ThisDog">
<meta property="og:description" content="Termine, Gassirunden und Gesundheit unseres Hundes – gemeinsam in ThisDog.">
<meta property="og:image" content="https://thisdog.app/media/og-einladung-rudel.jpg">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="ThisDog: „Komm in unser Rudel.“ Daneben das App-Symbol, ein gezeichneter Pudelkopf">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="Komm in unser Rudel bei ThisDog">
<meta name="twitter:description" content="Termine, Gassirunden und Gesundheit unseres Hundes – gemeinsam in ThisDog.">
<meta name="twitter:image" content="https://thisdog.app/media/og-einladung-rudel.jpg">
<title>Einladung ins Rudel · ThisDog</title>
<style>
	@font-face { font-family: Bri; src: url(/fonts/bricolage-grotesque-latin.woff2) format("woff2"); font-weight: 200 800; }
	:root { --bg: #F6F6F8; --ink: #241E2B; --ink2: #69627A; --accent: #EE6A24; --on-accent: #241E2B; --line: #E8E6EE; }
	@media (prefers-color-scheme: dark) { :root { --bg: #16141A; --ink: #F1EEF4; --ink2: #B3ACBF; --accent: #FF8746; --on-accent: #16141A; --line: #302B37; } }
	* { box-sizing: border-box; margin: 0; }
	body { background: var(--bg); color: var(--ink); font: 17px/1.5 -apple-system, system-ui, sans-serif; min-height: 100svh; display: grid; place-items: center; padding: 24px 16px; }
	main { max-width: 30rem; }
	h1 { font-family: Bri, system-ui; font-weight: 700; font-size: 2.4rem; line-height: 1.05; letter-spacing: -0.02em; margin: 28px 0 12px; }
	p { color: var(--ink2); margin-bottom: 14px; }
	ol { padding-left: 1.2em; color: var(--ink); }
	li { margin: 6px 0; }
	.mark { color: var(--accent); width: 72px; }
	.mark svg { width: 100%; height: auto; display: block; }
	.bad { color: var(--ink2); }
	.open { display: inline-block; background: var(--accent); color: var(--on-accent); font-weight: 600; text-decoration: none; padding: 14px 22px; border-radius: 999px; margin: 6px 0 18px; }
</style>
</head>
<body>
<main>
	<div class="mark" aria-hidden="true"><?= @file_get_contents(__DIR__ . '/icons/v2/stella-mark.svg') ?: '' ?></div>
	<?php // Beim kurzen Link steht das Geheimnis hinter dem „#“, das der Server nie sieht: Ob der Link vollständig ist, prüft die Seite selbst. ?>
	<div id="kaputt" hidden>
	<h1>Dieser Link ist unvollständig.</h1>
	<p class="bad">Bitte das Rudelmitglied, das dich eingeladen hat, um einen neuen Link.</p>
	</div>
	<div id="einladung">
	<h1>Du bist ins Rudel eingeladen.</h1>
	<p>Im Rudel teilt ihr euch Kalender, Termine und Gesundheitsdaten eines Hundes. Was einer einträgt, haben alle.</p>
	<ol>
		<li>Installiere ThisDog auf deinem iPhone, iPad oder Android-Telefon.</li>
		<li>Öffne diesen Link noch einmal auf dem Gerät. Er führt direkt in die App.</li>
	</ol>
	<?php // Android öffnet den Link nicht immer selbst in der App (etwa bei Testfassungen): Dieser Button tut es. ?>
	<?php if (stripos((string) ($_SERVER['HTTP_USER_AGENT'] ?? ''), 'Android') !== false): ?>
	<p><a class="open" id="open" href="intent://thisdog.app/rudel/<?= htmlspecialchars($secret) ?>#Intent;scheme=https;package=app.thisdog;end">In ThisDog öffnen</a></p>
	<?php endif; ?>
	<p>Der Link gilt einen Tag lang, für alle, denen er geschickt wurde.</p>
	</div>
	<script>
		// Was hinter dem „#“ steht, erreicht den Server nie. Ein intent://-Link kann kein „#“ weitergeben, deshalb
		// reist es hier als Zusatz mit: „e“ beim kurzen Link (das Geheimnis), „k“ beim alten (der Schlüssel).
		(function () {
			var hash = location.hash.slice(1), old = <?= json_encode($secret !== '') ?>;
			var e = /^[A-Za-z0-9_-]{22}$/.test(hash) ? hash : null;
			var k = new URLSearchParams(hash).get('k');
			if (!old && !e) { document.getElementById('kaputt').hidden = false; document.getElementById('einladung').hidden = true; return; }
			var a = document.getElementById('open');
			if (!a) return;
			if (e) a.href = a.href.replace(';end', ';S.e=' + e + ';end');
			else if (k && /^[A-Za-z0-9_-]{20,64}$/.test(k)) a.href = a.href.replace(';end', ';S.k=' + k + ';end');
		})();
	</script>
</main>
</body>
</html>
