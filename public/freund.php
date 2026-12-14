<?php
declare(strict_types=1);

/**
 * Die Seite hinter einer Freundes-Einladung: kurz thisdog.app/freund/#<Geheimnis>, früher thisdog.app/freund/<Geheimnis>#k=…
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
<meta property="og:url" content="https://thisdog.app/freund/">
<meta property="og:title" content="Unsere Hunde als Freunde? – ThisDog">
<meta property="og:description" content="Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide Gassi gehen.">
<meta property="og:image" content="https://thisdog.app/media/og-einladung-freund.jpg">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="ThisDog: „Unsere Hunde als Freunde?“ Daneben das App-Symbol, ein gezeichneter Pudelkopf">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="Unsere Hunde als Freunde? – ThisDog">
<meta name="twitter:description" content="Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide Gassi gehen.">
<meta name="twitter:image" content="https://thisdog.app/media/og-einladung-freund.jpg">
<title>Hundefreunde · ThisDog</title>
<style>
	@font-face { font-family: Bri; src: url(/fonts/bricolage-grotesque-latin.woff2) format("woff2"); font-weight: 200 800; }
	:root { --bg: #F6F6F8; --ink: #241E2B; --ink2: #69627A; --accent: #EE6A24; --line: #E8E6EE; }
	@media (prefers-color-scheme: dark) { :root { --bg: #16141A; --ink: #F1EEF4; --ink2: #B3ACBF; --accent: #FF8746; --line: #302B37; } }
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
</style>
</head>
<body>
<main>
	<div class="mark" aria-hidden="true"><?= @file_get_contents(__DIR__ . '/icons/v2/stella-mark.svg') ?: '' ?></div>
	<h1>Ein Hund möchte mit deinem befreundet sein.</h1>
	<p>Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide gerade Gassi gehen. So trefft ihr euch im Park.</p>
	<ol>
		<li>Installiere ThisDog auf deinem iPhone oder iPad.</li>
		<li>Öffne diesen Link noch einmal auf dem Gerät. Er führt direkt in die App.</li>
	</ol>
	<p>Der Link gilt sieben Tage und für einen Hund.</p>
</main>
</body>
</html>
