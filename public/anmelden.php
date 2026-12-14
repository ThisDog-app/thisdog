<?php
declare(strict_types=1);

/**
 * Anmelden im Browser: die Seite hinter dem Link aus der Anmeldemail.
 *
 * thisdog.app/anmelden/<Geheimnis> prüft den Link (api/auth.php?action=verify) und leitet hierher weiter, das Geheimnis
 * hinter dem „#“ – so steht es weder in Zugriffsprotokollen noch im Verlauf als Teil einer Adresse, die der Server sieht.
 * Angemeldet wird erst mit dem Button (POST confirm): Prüfdienste, die jeden Link in einer Mail aufrufen, bedienen keine
 * Buttons. Früher führte die Weiterleitung auf die Startseite, die nur noch Werbeseite ist und nichts bestätigte (SRV-32).
 *
 * Mit installierter App öffnet sich der Link meist gleich dort; diese Seite ist für den Browser.
 */
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('Referrer-Policy: no-referrer');
header('X-Robots-Tag: noindex, nofollow');
header("Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'");
?>
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Anmelden · ThisDog</title>
<style>
	@font-face { font-family: Bri; src: url(/fonts/bricolage-grotesque-latin.woff2) format("woff2"); font-weight: 200 800; }
	:root { --bg: #F6F6F8; --ink: #241E2B; --ink2: #69627A; --accent: #EE6A24; --on-accent: #241E2B; --line: #E8E6EE; --soft: #FDEADF; --soft-ink: #B5470F; }
	@media (prefers-color-scheme: dark) { :root { --bg: #16141A; --ink: #F1EEF4; --ink2: #B3ACBF; --accent: #FF8746; --on-accent: #16141A; --line: #302B37; --soft: #3A2519; --soft-ink: #FF8746; } }
	* { box-sizing: border-box; margin: 0; }
	body { background: var(--bg); color: var(--ink); font: 17px/1.5 -apple-system, system-ui, sans-serif; min-height: 100svh; display: grid; place-items: center; padding: 24px 16px; }
	main { max-width: 30rem; width: 100%; }
	h1 { font-family: Bri, system-ui; font-weight: 700; font-size: 2.2rem; line-height: 1.05; letter-spacing: -0.02em; margin: 28px 0 12px; }
	p { color: var(--ink2); margin-bottom: 14px; }
	.mark { color: var(--accent); width: 72px; }
	.mark svg { width: 100%; height: auto; display: block; }
	button { font: inherit; font-weight: 600; min-height: 52px; padding: 0 26px; border-radius: 999px; border: 0; cursor: pointer; background: var(--accent); color: var(--on-accent); margin: 6px 0 18px; }
	button:disabled { opacity: .4; cursor: default; }
	.code { font: 700 2rem/1 ui-monospace, Menlo, monospace; letter-spacing: .12em; background: var(--soft); color: var(--soft-ink); padding: 14px 18px; border-radius: 16px; display: inline-block; margin: 4px 0 16px; }
	[hidden] { display: none !important; }
</style>
</head>
<body>
<main>
	<div class="mark" aria-hidden="true"><?= @file_get_contents(__DIR__ . '/icons/v2/stella-mark.svg') ?: '' ?></div>

	<section id="bestaetigen" hidden>
		<h1>Anmeldung bestätigen</h1>
		<p id="warnung" hidden>Achtung: Du hast die Anmeldung in einem anderen Browser begonnen. Meldest du dich hier an, liegen deine bisherigen Einträge im anderen Browser. Dort kannst du stattdessen den Code aus der Mail eingeben.</p>
		<p>Tippe auf den Button, um dich in diesem Browser bei ThisDog anzumelden.</p>
		<button type="button" id="los">Jetzt anmelden</button>
		<p id="fehler" role="alert" hidden></p>
	</section>

	<section id="fertig" hidden>
		<h1>Du bist angemeldet.</h1>
		<p id="wer"></p>
		<div id="mitcode" hidden>
			<p>In der App gibst du diesen Code ein:</p>
			<div class="code" id="code"></div>
			<p>Er gilt 20 Minuten.</p>
		</div>
	</section>

	<section id="vorbei" hidden>
		<h1 id="vorbei-titel">Dieser Link gilt nicht mehr.</h1>
		<p id="vorbei-text">Er war 20 Minuten gültig und lässt sich nur einmal verwenden. Fordere in der App oder im Browser einfach einen neuen an.</p>
	</section>

	<script>
		(function () {
			var p = new URLSearchParams(location.hash.slice(1));
			var status = p.get('anmeldung') || '', t = p.get('t') || '';
			// Das Geheimnis verschwindet aus der Adresszeile (und damit aus Lesezeichen und Verlauf).
			try { history.replaceState(null, '', location.pathname); } catch (e) {}
			var show = function (id) { ['bestaetigen', 'fertig', 'vorbei'].forEach(function (s) { document.getElementById(s).hidden = s !== id; }); };
			var gone = function (title, text) {
				document.getElementById('vorbei-titel').textContent = title;
				if (text) document.getElementById('vorbei-text').textContent = text;
				show('vorbei');
			};
			if ((status === 'bestaetigen' || status === 'anderer-browser') && /^[A-Za-z0-9_-]{16,64}$/.test(t)) {
				document.getElementById('warnung').hidden = status !== 'anderer-browser';
				show('bestaetigen');
			} else if (status === 'zuviel') {
				gone('Zu viele Versuche.', 'Warte bitte eine Stunde und versuch es dann noch einmal.');
			} else {
				gone('Dieser Link gilt nicht mehr.');
				return;
			}
			var button = document.getElementById('los');
			button.addEventListener('click', function () {
				button.disabled = true;
				fetch('/api/auth.php?action=confirm', { method: 'POST', credentials: 'same-origin', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ t: t }) })
					.then(function (r) { return r.json().catch(function () { return { error: 'server' }; }); })
					.then(function (d) {
						if (d && d.ok) {
							document.getElementById('wer').textContent = 'Als ' + d.email + '.';
							if (d.code) { document.getElementById('code').textContent = d.code; document.getElementById('mitcode').hidden = false; }
							show('fertig');
						} else if (d && d.error === 'use_code') {
							gone('Bitte gib den Code ein.', 'Dieser Link meldet hier niemanden an. Gib in der App den sechsstelligen Code aus derselben Mail ein.');
						} else if (d && d.error === 'rate_limited') {
							gone('Zu viele Versuche.', 'Warte bitte eine Stunde und versuch es dann noch einmal.');
						} else if (d && d.error === 'expired') {
							gone('Dieser Link gilt nicht mehr.');
						} else {
							var f = document.getElementById('fehler');
							f.textContent = 'Das hat nicht geklappt. Bitte versuch es gleich noch einmal.';
							f.hidden = false;
							button.disabled = false;
						}
					})
					.catch(function () {
						var f = document.getElementById('fehler');
						f.textContent = 'Keine Verbindung. Bitte versuch es gleich noch einmal.';
						f.hidden = false;
						button.disabled = false;
					});
			});
		})();
	</script>
</main>
</body>
</html>
