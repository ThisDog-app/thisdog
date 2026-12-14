# Sicherheitslücken melden

Bitte **keine öffentlichen Issues, Pull Requests oder Diskussionen** für Sicherheitsprobleme. Eine Lücke,
die öffentlich beschrieben ist, bevor sie behoben ist, gefährdet die Daten aller, die ThisDog benutzen.

Stattdessen eine Mail an **hey@thisdog.app** mit dem Betreff „Sicherheit“:

- was betroffen ist (iOS, watchOS, Android, Server unter `public/`, Webseite),
- wie es sich nachstellen lässt, mit Version bzw. Commit,
- welche Folgen du erwartest (etwa: fremde Rudeldaten lesbar, Anmeldung ohne Mail, Schlüssel abgreifbar).

Wir bestätigen den Eingang so bald wie möglich, halten dich über die Behebung auf dem Laufenden und nennen
dich auf Wunsch, wenn die Lücke geschlossen ist. Bitte gib uns angemessen Zeit, bevor du etwas
veröffentlichst.

## Was dazugehört

Besonders interessiert sind wir an allem, was die Ende-zu-Ende-Verschlüsselung der Rudeldaten aushebelt
(`ios/ThisDog/Crypto/`, `android/app/src/main/java/app/thisdog/crypto/`), an Zugriffen auf fremde Konten,
Rudel oder Notfallpässe (`public/api/`) und an Wegen, die Anmeldung oder die Betreiberseiten
(`public/admin*.php`) zu umgehen.

Bitte teste nur mit eigenen Konten und auf einem eigenen Server (siehe README, „Server lokal“), nicht mit
Daten anderer auf thisdog.app, und ohne Last, die den Betrieb stört.

## Bekannte Grenzen (bewusst so)

- **Kein Schlüsselwechsel beim Entfernen.** Wer aus einem Rudel entfernt wird, geht oder dessen Betreuungszeitraum
  endet, behält den Rudel-Schlüssel auf seinen Geräten (und ggf. im iCloud-Schlüsselbund). Der Server sperrt ihn
  sofort aus: kein Abholen, keine Mitteilungen, seine eigenen Einladungen verfallen, und mit keinem Link, der vor dem
  Entfernen entstand, kommt er wieder hinein. Gelänge ihm aber eine Kopie der Serverdaten (Datenbankauszug, Sicherung,
  Leck beim Hoster), könnte er auch Einträge lesen, die nach seinem Ausscheiden geschrieben wurden. Ein Wechsel auf
  einen neuen Schlüssel mit Neuverschlüsselung aller Daten wäre ein großer Umbau aller Apps; wir haben uns vorerst
  dagegen entschieden. Den Wiederherstellungsschlüssel zeigen die Apps nur Besitzern.
- **Hundesitter haben den vollen Rudel-Schlüssel.** „Nur das Nötige“ setzt der Server als Zugriffsschutz nach Art
  durch, nicht kryptografisch.
- **Metadaten:** Der Server sieht je Datensatz Art, Kennung, Zeitstempel und Autor, bei der Versorgung steckt Tag und
  Mahlzeit in der Kennung.
- **Einladungslinks** gelten einen Tag für alle, die sie haben. Wer einen Link weiterleitet, lädt mit ein.
