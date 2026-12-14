#!/bin/bash
# Prüft das Rudel auf einem lokalen PHP-Server: Umzug alter Daten, Trennung der Konten,
# Einladen, Beitreten, Abgleich in beide Richtungen, Grenzen. Aufruf: tests/rudel-test.sh
# Braucht php und curl; legt alles in einem Wegwerfordner an.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); PORT=8097; FAIL=0
trap 'kill $SRV 2>/dev/null; rm -rf "$T"' EXIT
cat > "$T/config.php" <<PHP
<?php return ['DATA_DIR' => '$T/daten', 'APP_URL' => 'https://thisdog.app'];
PHP
mkdir -p "$T/daten" "$T/alt"
export STELLA_CONFIG="$T/config.php"

ok()   { echo "  ✔ $1"; }
nein() { echo "  ✘ $1"; FAIL=1; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else nein "$1 (erwartet „$3“, war „$2“)"; fi; }

echo "1. Umzug einer Datenbank im Stand vor dem Rudel"
# Stand vor dem Rudel (vor Commit 0e1e7f7), als Datei abgelegt: Das öffentliche Repository hat keine ältere Geschichte.
cp "$ROOT/tests/vorlagen/lib-db-vor-rudel.php" "$T/alt/lib-db.php"
cp "$ROOT/public/api/lib.php" "$T/alt/lib.php"
cat > "$T/alt/anlegen.php" <<'PHP'
<?php
require __DIR__ . '/lib-db.php';
$pdo = db();
$pdo->exec("INSERT INTO accounts (email, created_at) VALUES ('alt@example.org', 1700000000)");
$pdo->prepare('INSERT INTO records (account_id, kind, record_id, payload, updated_at, rev) VALUES (1, ?, ?, ?, 1, 1)')
    ->execute(['event', 'evt_alt', json_encode(['title' => 'Alter Termin'])]);
echo (int) $pdo->query('PRAGMA user_version')->fetchColumn();
PHP
php "$T/alt/anlegen.php" > "$T/v"
check "alte Datenbank steht auf Version 8" "$(cat $T/v)" "8"
php -r '
  require "'"$ROOT"'/public/api/lib-pack.php";
  $pdo = db();
  echo (int) $pdo->query("PRAGMA user_version")->fetchColumn(), " ";
  echo $pdo->query("SELECT COUNT(*) FROM pack_members WHERE account_id = 1")->fetchColumn(), " ";
  echo $pdo->query("SELECT p.record_id FROM pack_records p JOIN pack_members m ON m.pack_id = p.pack_id WHERE m.account_id = 1")->fetchColumn(), " ";
  echo $pdo->query("SELECT COUNT(*) FROM sqlite_master WHERE name = \"records_vor_rudel\"")->fetchColumn();
' > "$T/m"
check "Umzug: aktuelle Version, eigenes Rudel, Termin dort, Klartext-Sicherung entfernt" "$(cat $T/m)" "26 1 evt_alt 0"

# Zwei Konten mit Sitzung, direkt angelegt.
php -r '
  require "'"$ROOT"'/public/api/lib-pack.php";
  $pdo = db();
  foreach (["anna@example.org" => "sitzung-anna-0123456789", "ben@example.org" => "sitzung-ben-0123456789", "cleo@example.org" => "sitzung-cleo-0123456789"] as $mail => $s) {
    $pdo->prepare("INSERT INTO accounts (email, created_at) VALUES (?, ?)")->execute([$mail, time()]);
    $id = (int) $pdo->lastInsertId();
    $pdo->prepare("INSERT INTO sessions (token_hash, account_id, created_at, expires_at, last_seen_at) VALUES (?, ?, ?, ?, ?)")
        ->execute([secret_hash($s), $id, time(), time() + 3600, time()]);
  }'

TMPDIR="$T" php -S 127.0.0.1:$PORT -t "$ROOT/public" > "$T/server.log" 2>&1 & SRV=$!
sleep 1
A="Cookie: stella_session=sitzung-anna-0123456789"; B="Cookie: stella_session=sitzung-ben-0123456789"; C="Cookie: stella_session=sitzung-cleo-0123456789"
api() { if [ -n "${3:-}" ]; then curl -sg -H "$1" -H "Content-Type: application/json" -d "$3" "http://127.0.0.1:$PORT/api/$2"; else curl -sg -H "$1" "http://127.0.0.1:$PORT/api/$2"; fi; }
j() { php -r '$d = json_decode(stream_get_contents(STDIN), true); echo '"$1"';'; }

echo "2. Jedes Konto hat sein eigenes Rudel"
api "$A" "sync.php?action=push" '{"records":[{"kind":"event","id":"evt_1","updatedAt":1000,"payload":{"title":"Tierarzt"}}]}' > /dev/null
check "Ben sieht Annas Termin nicht" "$(api "$B" 'sync.php?action=pull&since=0' | j 'count($d["records"])')" "0"
PACK_A=$(api "$A" "pack.php?action=list" | j '$d["packs"][0]["id"]')
check "Ben darf Annas Rudel nicht lesen" "$(api "$B" "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["error"] ?? "kein Fehler"')" "not_a_member"

echo "3. Einladen und Beitreten"
URL=$(api "$A" "pack.php?action=invite" "{\"pack\":$PACK_A}" | j '$d["url"]')
SECRET=${URL##*/rudel/}
case "$URL" in https://thisdog.app/rudel/*) ok "Einladungslink $URL";; *) nein "Einladungslink: $URL";; esac
check "Einladungsseite antwortet" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/rudel.php?t=$SECRET")" "200"
check "Ben tritt bei" "$(api "$B" "pack.php?action=join" "{\"invite\":\"$SECRET\"}" | j '$d["pack"]')" "$PACK_A"
check "Ben ein zweites Mal: schon Mitglied" "$(api "$B" "pack.php?action=join" "{\"invite\":\"$SECRET\"}" | j 'json_encode($d["already"] ?? null)')" "true"
check "Derselbe Link reicht für mehrere: Cleo kommt auch hinein" "$(api "$C" "pack.php?action=join" "{\"invite\":\"$SECRET\"}" | j '$d["pack"] ?? $d["error"]')" "$PACK_A"
api "$A" "pack.php?action=name" '{"pack":'"$PACK_A"',"name":"Anna"}' > /dev/null
check "Im Rudel: drei Mitglieder, Anna mit Namen, ohne Namen kein Teil der E-Mail" "$(api "$B" "pack.php?action=list" | j 'implode(",", array_column(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"], "name"))')" "Anna,Rudelmitglied,Rudelmitglied"
check "Ben sieht jetzt Annas Termin" "$(api "$B" "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["records"][0]["payload"]["title"]')" "Tierarzt"
ANNA_ID=$(api "$A" "pack.php?action=list" | j '$d["me"]')
check "…und weiß, dass Anna ihn eingetragen hat" "$(api "$B" "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["records"][0]["by"]')" "$ANNA_ID"
api "$B" "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"event","id":"evt_1","updatedAt":2000,"payload":{"title":"Tierarzt, 10:30"}}]}' > /dev/null
check "Bens Änderung kommt bei Anna an" "$(api "$A" 'sync.php?action=pull&since=0' | j '$d["records"][0]["payload"]["title"]')" "Tierarzt, 10:30"
api "$A" "sync.php?action=push" '{"records":[{"kind":"event","id":"evt_1","updatedAt":1500,"payload":{"title":"veraltet"}}]}' > /dev/null
check "Eine ältere Fassung überschreibt nicht" "$(api "$B" "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["records"][0]["payload"]["title"]')" "Tierarzt, 10:30"

STRECKE=$(php -r 'echo str_repeat("_ibE~", 6000);')
api "$B" "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"walk","id":"walk_1","updatedAt":3000,"payload":{"meters":1840,"path":"'"$STRECKE"'"}}]}' > /dev/null
check "Eine lange Runde kommt im Rudel an" "$(api "$A" 'sync.php?action=pull&since=0' | j 'implode(",", array_map(fn($r) => $r["kind"], $d["records"]))')" "event,walk"

echo "4. Grenzen"
check "Unbekannte Einladung" "$(api "$B" "pack.php?action=join" '{"invite":"gibt-es-nicht-0123456789"}' | j '$d["error"]')" "invite_unknown"
check "Ohne Anmeldung kein Zugriff" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/sync.php?action=pull")" "401"
check "Ben verlässt das Rudel" "$(api "$B" "pack.php?action=leave" "{\"pack\":$PACK_A}" | j 'json_encode($d["packRemoved"])')" "false"
check "Annas Daten bleiben" "$(api "$A" 'sync.php?action=pull&since=0' | j 'count($d["records"])')" "2"
check "Ben kann Annas Rudel nicht mehr lesen" "$(api "$B" "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["error"] ?? "kein Fehler"')" "not_a_member"
check "Universal-Links-Datei ist gültiges JSON" "$(php -r 'echo json_decode(file_get_contents("'"$ROOT"'/public/.well-known/apple-app-site-association"), true)["applinks"]["details"][0]["appIDs"][0];')" "Z42VKTJ79H.app.thisDog"

echo "5. Ohne E-Mail: Konto für das Gerät, mit einem Tipp ins Rudel"
JAR="$T/geraet.txt"
dev() { curl -s -b "$JAR" -c "$JAR" -H "Content-Type: application/json" ${2:+-d "$2"} "http://127.0.0.1:$PORT/api/$1"; }
check "Konto ohne E-Mail entsteht" "$(dev 'auth.php?action=start' '{}' | j 'json_encode([$d["signedIn"], $d["email"]])')" '[true,null]'
check "angemeldet, ohne Adresse" "$(dev 'auth.php?action=me' | j 'json_encode([$d["signedIn"], $d["email"]])')" '[true,null]'
check "Ein zweiter Start bleibt beim selben Konto" "$(dev 'auth.php?action=start' '{}' | j 'json_encode($d["signedIn"])')" "true"
check "Konten insgesamt (vier mit Adresse, eins ohne)" "$(php -r 'require "'"$ROOT"'/public/api/lib-db.php"; echo db()->query("SELECT COUNT(*) FROM accounts")->fetchColumn(), " ", db()->query("SELECT COUNT(*) FROM accounts WHERE email IS NULL")->fetchColumn();')" "5 1"
check "Mit derselben Einladung ins Rudel" "$(dev 'pack.php?action=join' "{\"invite\":\"$SECRET\"}" | j '$d["pack"] ?? $d["error"]')" "$PACK_A"
check "Name ohne Adresse: Rudelmitglied" "$(dev 'pack.php?action=list' | j 'end(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"])["name"]')" "Rudelmitglied"
check "Sieht Annas Termin" "$(dev "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["records"][0]["payload"]["title"] ?? "nichts"')" "Tierarzt, 10:30"
# E-Mail später hinzufügen: ein Code für dieses Konto (wie aus der Mail) hängt die Adresse an.
php -r 'require "'"$ROOT"'/public/api/lib-db.php"; $pdo = db(); $id = (int) $pdo->query("SELECT id FROM accounts WHERE email IS NULL")->fetchColumn();
  $pdo->prepare("INSERT INTO login_tokens (token_hash, account_id, created_at, expires_at, code_hash, email, from_app) VALUES (?, ?, ?, ?, ?, ?, 1)")
      ->execute([secret_hash("t-geraet"), $id, time(), time() + 600, secret_hash("123456"), "dora@example.org"]);'
check "Code bestätigt" "$(dev 'auth.php?action=code' '{"email":"dora@example.org","code":"123456"}' | j 'json_encode($d["signedIn"] ?? $d)')" "true"
check "Adresse hängt jetzt am Gerätekonto, Rudel bleibt" "$(dev 'auth.php?action=me' | j '$d["email"]') $(dev 'pack.php?action=list' | j 'count($d["packs"])')" "dora@example.org 1"
check "Admin-Liste verträgt Konten ohne Adresse" "$(php -l "$ROOT/public/admin.php" > /dev/null && echo ok)" "ok"

echo "5b. Anmeldecode gehört zum Gerät, das ihn angefordert hat"
JV="$T/eva.txt"; JX="$T/fremd.txt"
rq() { curl -s -b "$1" -c "$1" -H "Content-Type: application/json" -d '{"email":"eva@example.org","app":true}' "http://127.0.0.1:$PORT/api/auth.php?action=request"; }
CV=$(rq "$JV" | j '$d["devCode"] ?? "kein Code"')
rq "$JX" > /dev/null
for i in 1 2 3; do curl -s -H "Content-Type: application/json" -d '{"email":"eva@example.org","code":"000000"}' "http://127.0.0.1:$PORT/api/auth.php?action=code" > /dev/null; done
check "Fremde Anforderung und falsche Versuche ohne Cookie stören Evas Code nicht" "$(curl -s -b "$JV" -c "$JV" -H "Content-Type: application/json" -d '{"email":"eva@example.org","code":"'"$CV"'"}' "http://127.0.0.1:$PORT/api/auth.php?action=code" | j 'json_encode($d["signedIn"] ?? $d)')" "true"

echo "5c. Anmeldecode ohne Cookie raten: nach 10 Fehlversuchen gesperrt, auch mit dem richtigen Code"
JR="$T/raten.txt"
CR=$(curl -s -b "$JR" -c "$JR" -H "Content-Type: application/json" -d '{"email":"rate@example.org","app":true}' "http://127.0.0.1:$PORT/api/auth.php?action=request" | j '$d["devCode"] ?? "kein Code"')
FALSCH=$([ "$CR" = "000000" ] && echo 111111 || echo 000000)
CODES=""
for i in $(seq 1 12); do CODES="$CODES $(curl -s -o /dev/null -w '%{http_code}' -H "Content-Type: application/json" -d '{"email":"rate@example.org","code":"'"$FALSCH"'"}' "http://127.0.0.1:$PORT/api/auth.php?action=code")"; done
check "Ohne Cookie: zehnmal falsch, danach Sperre" "$(echo $CODES | tr ' ' '\n' | sort | uniq -c | awk '{print $2"x"$1}' | tr '\n' ' ')" "422x10 429x2 "
check "…auch der richtige Code hilft ohne Cookie nicht mehr" "$(curl -s -o /dev/null -w '%{http_code}' -H "Content-Type: application/json" -d '{"email":"rate@example.org","code":"'"$CR"'"}' "http://127.0.0.1:$PORT/api/auth.php?action=code")" "429"
check "…das Gerät, das ihn angefordert hat, kommt trotzdem hinein" "$(curl -s -b "$JR" -c "$JR" -H "Content-Type: application/json" -d '{"email":"rate@example.org","code":"'"$CR"'"}' "http://127.0.0.1:$PORT/api/auth.php?action=code" | j 'json_encode($d["signedIn"] ?? $d)')" "true"

echo "5d. Fremder Anmeldelink meldet die App nicht um"
JA="$T/angreifer.txt"; JO="$T/opfer.txt"
appreq() { curl -s -A "ThisDog/21 CFNetwork" -b "$1" -c "$1" -H "Content-Type: application/json" ${3:+-d "$3"} "http://127.0.0.1:$PORT/api/$2"; }
appreq "$JO" 'auth.php?action=start' '{}' > /dev/null
LINK=$(appreq "$JA" 'auth.php?action=request' '{"email":"angreifer@example.org","app":true}' | j '$d["devLink"] ?? ""')
TOK=${LINK##*/}
check "Opfer-App löst den fremden Link nicht ein" "$(appreq "$JO" 'auth.php?action=confirm' '{"t":"'"$TOK"'"}' | j '$d["error"] ?? "eingelöst"') $(appreq "$JO" 'auth.php?action=me' | j 'json_encode($d["email"])')" "use_code null"
check "…die App, die ihn angefordert hat, schon" "$(appreq "$JA" 'auth.php?action=confirm' '{"t":"'"$TOK"'"}' | j '$d["email"] ?? $d["error"]')" "angreifer@example.org"

echo "6. Rollen und Mitteilungen"
SURL=$(api "$A" "pack.php?action=invite" '{"pack":'"$PACK_A"',"role":"sitter"}' | j '$d["url"]')
SSEC=${SURL##*/rudel/}
J2="$T/sitter.txt"
# Mit -g (ohne URL-Globbing) und immer zitiert: Arrays wie ["notfall"] kommen sonst nicht heil an.
sit() { if [ -n "${2:-}" ]; then curl -sg -b "$J2" -c "$J2" -H "Content-Type: application/json" -d "$2" "http://127.0.0.1:$PORT/api/$1"; else curl -sg -b "$J2" -c "$J2" "http://127.0.0.1:$PORT/api/$1"; fi; }
sit 'auth.php?action=start' '{}' > /dev/null
check "Hundesitterin tritt bei" "$(sit 'pack.php?action=join' "{\"invite\":\"$SSEC\"}" | j '$d["pack"] ?? $d["error"]')" "$PACK_A"
SID=$(sit 'pack.php?action=list' | j '$d["me"]')
mem() { api "$A" "pack.php?action=list" | php -r '$d = json_decode(stream_get_contents(STDIN), true); $m = array_values(array_filter(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"], fn($m) => $m["id"] == '"$1"'))[0]; echo '"$2"';'; }
check "…als Hundesitterin, will von sich aus nichts" "$(mem $SID '$m["role"] . " " . implode(",", $m["notifyWanted"]) . "|" . implode(",", $m["notifyAllowed"])')" "sitter |termine,gesundheit,tagebuch,notfall,alltag,bericht"
check "Anna (Besitzerin) bekommt alles" "$(mem $ANNA_ID '$m["role"] . " " . implode(",", $m["notifyWanted"])')" "owner termine,gesundheit,tagebuch,notfall,alltag,bericht"
check "Hundesitter laden nicht ein" "$(sit 'pack.php?action=invite' "{\"pack\":$PACK_A}" | j '$d["error"] ?? "eingeladen"')" "not_owner"
check "…und vergeben keine Rollen" "$(sit 'pack.php?action=role' '{"pack":'"$PACK_A"',"member":'"$SID"',"role":"owner"}' | j '$d["error"] ?? "geändert"')" "not_owner"
check "Sitterin wünscht sich Notfälle" "$(sit 'pack.php?action=notify' '{"pack":'"$PACK_A"',"member":'"$SID"',"wanted":["notfall","termine"]}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "…aber nicht für Anna" "$(sit 'pack.php?action=notify' '{"pack":'"$PACK_A"',"member":'"$ANNA_ID"',"wanted":[]}' | j '$d["error"] ?? "geändert"')" "not_yours"
check "Anna erlaubt ihr nur Notfälle" "$(api "$A" "pack.php?action=notify" '{"pack":'"$PACK_A"',"member":'"$SID"',"allowed":["notfall"]}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "Wer was sichtbar bekommt: Sitterin nur Notfall" "$(php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; $m = pack_notify_map(db(), '"$PACK_A"'); echo implode(",", $m['"$SID"'] ?? ["fehlt:" . implode("/", array_keys($m))]);')" "notfall"
# Ein weitergereichter Sitter-Link soll nicht reichen, um alles zu löschen: Fremde Einträge höchstens 30 pro Stunde.
MASSE=$(php -r '$r = []; for ($i = 0; $i < 32; $i++) $r[] = ["kind" => "event", "id" => "masse_$i", "updatedAt" => 5000, "payload" => ["title" => "Termin $i"]]; echo json_encode(["records" => $r]);')
api "$A" "sync.php?action=push&pack=$PACK_A" "$MASSE" > /dev/null
GRAB=$(php -r '$r = []; for ($i = 0; $i < 32; $i++) $r[] = ["kind" => "event", "id" => "masse_$i", "updatedAt" => 6000, "payload" => null]; echo json_encode(["records" => $r, "since" => 0]);')
check "Hundesitterin löscht 30 fremde Einträge, nicht mehr" "$(sit "sync.php?action=push&pack=$PACK_A" "$GRAB" | j '$d["stored"] . " " . ($d["refused"] ?? 0) . " " . count(array_filter($d["records"], fn($r) => str_starts_with($r["id"], "masse_") && $r["payload"] !== null && $r["updatedAt"] > 6000))')" "30 2 2"
check "…die übrigen bleiben für alle da" "$(api "$A" "sync.php?action=pull&since=0&pack=$PACK_A" | j 'count(array_filter($d["records"], fn($r) => str_starts_with($r["id"], "masse_") && $r["payload"] !== null))')" "2"
check "Eigene Einträge darf sie weiter ändern" "$(sit "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"event","id":"masse_0","updatedAt":7000,"payload":{"title":"neu"}}]}' | j '$d["stored"]')" "1"
check "Die letzte Besitzerin bleibt Besitzerin" "$(api "$A" "pack.php?action=role" '{"pack":'"$PACK_A"',"member":'"$ANNA_ID"',"role":"sitter"}' | j '$d["error"] ?? "geändert"')" "last_owner"
check "Anna macht die Sitterin zur Besitzerin" "$(api "$A" "pack.php?action=role" '{"pack":'"$PACK_A"',"member":'"$SID"',"role":"owner"}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "…jetzt darf sie einladen" "$(sit 'pack.php?action=invite' '{"pack":'"$PACK_A"',"role":"sitter"}' | j 'isset($d["url"]) ? "ja" : $d["error"]')" "ja"
check "Mitteilungstexte haben ihre Art" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; echo change_text("A", [["kind"=>"event","deleted"=>false,"new"=>true]])["kind"], " ", change_text("A", [["kind"=>"notes","deleted"=>false,"new"=>true]])["kind"], " ", change_text("A", [["kind"=>"weight","deleted"=>false,"new"=>true]])["kind"];')" "termine tagebuch gesundheit"

echo "7. Mehrere Hunde: eigener Hund und Hund als Hundesitter, getrennt"
J3="$T/finn.txt"
finn() { if [ -n "${2:-}" ]; then curl -sg -b "$J3" -c "$J3" -H "Content-Type: application/json" -d "$2" "http://127.0.0.1:$PORT/api/$1"; else curl -sg -b "$J3" -c "$J3" "http://127.0.0.1:$PORT/api/$1"; fi; }
finn 'auth.php?action=start' '{}' > /dev/null
FURL=$(api "$A" "pack.php?action=invite" '{"pack":'"$PACK_A"',"role":"sitter"}' | j '$d["url"]')
check "Beitreten nennt die Rolle" "$(finn 'pack.php?action=join' "{\"invite\":\"${FURL##*/rudel/}\"}" | j '($d["pack"] ?? $d["error"]) . " " . ($d["role"] ?? "keine")')" "$PACK_A sitter"
check "…auch beim zweiten Mal" "$(finn 'pack.php?action=join' "{\"invite\":\"${FURL##*/rudel/}\"}" | j '$d["role"] ?? "keine"')" "sitter"
OWN=$(finn 'pack.php?action=create' '{}' | j '$d["pack"] ?? $d["error"]')
check "Eigenes Rudel für den eigenen Hund, daneben" "$(finn 'pack.php?action=list' | j 'count($d["packs"])')" "2"
finn "sync.php?action=push&pack=$OWN" '{"records":[{"kind":"event","id":"evt_bello","updatedAt":9000,"payload":{"title":"Bello: Tierarzt"}}]}' > /dev/null
finn "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"walk","id":"walk_finn","updatedAt":9000,"payload":{"meters":900}}]}' > /dev/null
check "Annas Rudel sieht Bellos Termin nicht" "$(api "$A" "sync.php?action=pull&since=0&pack=$PACK_A" | j 'json_encode(in_array("evt_bello", array_column($d["records"], "id")))')" "false"
check "…aber Finns Runde mit Annas Hund" "$(api "$A" "sync.php?action=pull&since=0&pack=$PACK_A" | j 'json_encode(in_array("walk_finn", array_column($d["records"], "id")))')" "true"
check "Bellos Rudel hat nur Bello" "$(finn "sync.php?action=pull&since=0&pack=$OWN" | j 'implode(",", array_column($d["records"], "id"))')" "evt_bello"
check "Anna kommt nicht an Finns eigenen Hund" "$(api "$A" "sync.php?action=pull&since=0&pack=$OWN" | j '$d["error"] ?? "kein Fehler"')" "not_a_member"

echo "8. Aufräumen: verwaiste Rudel aus der Zeit, als Beitreten alles ins neue Rudel zog"
php -r '
  require "'"$ROOT"'/public/api/lib-pack.php";
  $pdo = db();
  $cleo = (int) $pdo->query("SELECT id FROM accounts WHERE email = \"cleo@example.org\"")->fetchColumn();
  $rec = $pdo->prepare("INSERT INTO pack_records (pack_id, kind, record_id, payload, updated_at, rev) VALUES (?, ?, ?, ?, 1, 1)");
  $alt = create_pack($pdo, $cleo); $rec->execute([$alt, "event", "evt_1", "{}"]); $rec->execute([$alt, "friendkey", "f1", "{}"]);
  $eigen = create_pack($pdo, $cleo); $rec->execute([$eigen, "event", "nur_hier", "{}"]);
  $leer = create_pack($pdo, $cleo);
  $pass = create_pack($pdo, $cleo); $pdo->prepare("INSERT INTO emergency_cards (pack_id, token, payload, updated_at) VALUES (?, ?, ?, ?)")->execute([$pass, "tok-cleo-0123456789", "{}", time()]);
  file_put_contents("'"$T"'/ids", "$alt $eigen $leer $pass");
  $pdo->exec("PRAGMA user_version = 22");
' 2> "$T/fehler"
read ALT EIGEN LEER PASS < "$T/ids"
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; $pdo = db(); foreach (['"$ALT,$EIGEN,$LEER,$PASS,$PACK_A"'] as $p) echo $pdo->query("SELECT COUNT(*) FROM packs WHERE id = $p")->fetchColumn();' > "$T/rest"
check "Verwaist und leer verschwinden; eigene Daten, Notfallpass und das gemeinsame Rudel bleiben" "$(cat $T/rest)" "01011"
check "…Finns eigenes Rudel (nur er, eigene Daten) bleibt" "$(finn 'pack.php?action=list' | j 'count($d["packs"])')" "2"

echo "9. Alltag: neue Arten, was Hundesitter sehen, Betreuungszeitraum"
api "$A" "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"notes","id":"note_1","updatedAt":9100,"payload":{"text":"Durchfall"}},{"kind":"care","id":"2026-11-12_futter_0","updatedAt":9100,"payload":{"what":"futter"}},{"kind":"handover","id":"handover","updatedAt":9100,"payload":{"meals":[]}}]}' > /dev/null
check "Neue Arten werden angenommen" "$(api "$A" "sync.php?action=pull&since=0&pack=$PACK_A" | j 'implode(",", array_values(array_intersect(["care","handover"], array_column($d["records"], "kind"))))')" "care,handover"
check "Sitter sieht vorgegeben alles" "$(finn "sync.php?action=pull&since=0&pack=$PACK_A" | j 'json_encode(in_array("note_1", array_column($d["records"], "id")))')" "true"
check "Sitter darf den Umfang nicht ändern" "$(finn 'pack.php?action=scope' '{"pack":'"$PACK_A"',"scope":"all"}' | j '$d["error"] ?? "geändert"')" "not_owner"
check "Anna: nur das Nötige" "$(api "$A" 'pack.php?action=scope' '{"pack":'"$PACK_A"',"scope":"limited"}' | j '$d["sitterScope"] ?? $d["error"]')" "limited"
check "…steht in der Liste" "$(finn 'pack.php?action=list' | j 'array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["sitterScope"]')" "limited"
check "Sitter bekommt das Tagebuch nicht mehr, Füttern schon" "$(finn "sync.php?action=pull&since=0&pack=$PACK_A" | j 'json_encode([in_array("note_1", array_column($d["records"], "id")), in_array("2026-11-12_futter_0", array_column($d["records"], "id"))])')" "[false,true]"
check "…und kann es nicht schreiben" "$(finn "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"notes","id":"note_finn","updatedAt":9200,"payload":{"text":"x"}}]}' | j '$d["stored"]')" "0"
check "Besitzer:innen sehen weiter alles" "$(api "$A" "sync.php?action=pull&since=0&pack=$PACK_A" | j 'json_encode(in_array("note_1", array_column($d["records"], "id")))')" "true"
api "$A" 'pack.php?action=scope' '{"pack":'"$PACK_A"',"scope":"all"}' > /dev/null
FIN_ID=$(finn 'pack.php?action=list' | j '$d["me"]')
check "Zeitraum setzen" "$(api "$A" 'pack.php?action=access' '{"pack":'"$PACK_A"',"member":'"$FIN_ID"',"from":"2026-11-14","until":"2099-11-18"}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "…steht beim Mitglied" "$(api "$A" 'pack.php?action=list' | j '(fn($m) => $m["from"] . "/" . $m["until"])(array_values(array_filter(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"], fn($m) => $m["id"] == '"$FIN_ID"'))[0])')" "2026-11-14/2099-11-18"
check "Ende vor Beginn geht nicht" "$(api "$A" 'pack.php?action=access' '{"pack":'"$PACK_A"',"member":'"$FIN_ID"',"from":"2026-11-14","until":"2026-11-01"}' | j '$d["error"] ?? "geändert"')" "bad_range"
check "Vorbei: Zeitraum endete vor drei Tagen" "$(api "$A" 'pack.php?action=access' '{"pack":'"$PACK_A"',"member":'"$FIN_ID"',"from":null,"until":"'"$(date -v-3d +%F)"'"}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "…Finn ist draußen, sein eigener Hund bleibt" "$(finn "sync.php?action=pull&since=0&pack=$PACK_A" | j '$d["error"] ?? "drin"') $(finn 'pack.php?action=list' | j 'count($d["packs"])')" "not_a_member 1"
ZURL=$(api "$A" "pack.php?action=invite" '{"pack":'"$PACK_A"',"role":"sitter","from":"'"$(date +%F)"'","until":"2099-12-05"}' | j '$d["url"]')
check "Einladung mit Zeitraum: Finn kommt wieder hinein, mit Zeitraum" "$(finn 'pack.php?action=join' "{\"invite\":\"${ZURL##*/rudel/}\"}" | j '$d["pack"] ?? $d["error"]') $(api "$A" 'pack.php?action=list' | j 'array_values(array_filter(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"], fn($m) => $m["id"] == '"$FIN_ID"'))[0]["until"]')" "$PACK_A 2099-12-05"
check "Ein Dokument darf größer sein als ein Termin" "$(api "$A" "sync.php?action=push&pack=$PACK_A" "{\"records\":[{\"kind\":\"doc\",\"id\":\"doc_1\",\"updatedAt\":9300,\"payload\":{\"jpeg\":\"$(php -r 'echo str_repeat("A", 300000);')\"}}]}" | j '$d["stored"]')" "1"
check "Kommentar und Übernahme am Termin" "$(api "$A" "sync.php?action=push&pack=$PACK_A" '{"records":[{"kind":"take","id":"evt_1@2026-11-20","updatedAt":9400,"payload":{"who":1}},{"kind":"comment","id":"cmt_1","updatedAt":9400,"payload":{"text":"ab 11"}}]}' | j '$d["stored"]') $(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; foreach ([[["kind"=>"comment","id"=>"c","new"=>true,"deleted"=>false]], [["kind"=>"take","id"=>"t","new"=>false,"deleted"=>false]], [["kind"=>"take","id"=>"t","new"=>false,"deleted"=>true]], [["kind"=>"event","id"=>"e","new"=>true,"deleted"=>false],["kind"=>"comment","id"=>"c","new"=>true,"deleted"=>false]]] as $c) { $t = change_text("A", $c) ?? everyday_text("A", $c); echo $t === null ? "-" : $t["body"], "|"; }')" "2 hat einen Termin kommentiert.|hat eingeteilt, wer einen Termin übernimmt.|-|hat einen Termin eingetragen.|"
check "Mitteilungen im Alltag" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; foreach ([[["kind"=>"report","id"=>"rep_1","new"=>true,"deleted"=>false]], [["kind"=>"walk","id"=>"w","new"=>true,"deleted"=>false]], [["kind"=>"care","id"=>"2026-11-12_futter_0","new"=>true,"deleted"=>false]], [["kind"=>"care","id"=>"2026-11-12_med_m1_0800","new"=>true,"deleted"=>false]], [["kind"=>"walk","id"=>"w","new"=>false,"deleted"=>false]]] as $c) { $t = change_text("A", $c) ?? everyday_text("A", $c); echo $t === null ? "-" : $t["kind"] . ":" . $t["body"], "|"; }')" "bericht:hat einen Bericht geschickt.|alltag:war mit dem Hund unterwegs.|alltag:hat gefüttert.|alltag:hat das Medikament gegeben.|-|"
check "Feed: Kommentare und Reaktionen melden sich mit Ziel" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; foreach ([[["kind"=>"reply","id"=>"report/rep_1#k3j2","new"=>true,"deleted"=>false]], [["kind"=>"reply","id"=>"walk/w_9#x","new"=>true,"deleted"=>false]], [["kind"=>"reaction","id"=>"report/rep_1@5","new"=>true,"deleted"=>false]], [["kind"=>"reaction","id"=>"report/rep_1@5","new"=>true,"deleted"=>true]], [["kind"=>"reaction","id"=>"walk/w_9@5","new"=>true,"deleted"=>false],["kind"=>"walk","id"=>"w_8","new"=>true,"deleted"=>false]]] as $c) { $t = everyday_text("A", $c); echo $t === null ? "-" : $t["kind"] . ":" . $t["say"] . ":" . ($t["item"] ?? "") . ":" . ($t["ref"] ?? ""), "|"; }')" "bericht:reply_report:report/rep_1:rep_1|alltag:reply_walk:walk/w_9:|bericht:react_report:report/rep_1:rep_1|-|alltag:walk:walk/w_8:|"
check "Nutzdaten sagen, wohin das Antippen führt" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; $c = fn($x) => change_text("A", $x) ?? everyday_text("A", $x); echo json_encode([change_payload(7, 1, $c([["kind"=>"event","id"=>"evt_9","new"=>true,"deleted"=>false]])), change_payload(7, 1, $c([["kind"=>"event","id"=>"evt_9","new"=>false,"deleted"=>true]]))["ref"] ?? "-", change_payload(7, 1, $c([["kind"=>"report","id"=>"rep_2","new"=>true,"deleted"=>false]]))["ref"], change_payload(7, 1, $c([["kind"=>"notes","id"=>"n","new"=>true,"deleted"=>false]]))["kind"], change_payload(7, 1, null), alert_payload(7, "entlaufen", ["title"=>"T","body"=>"B"], true)], JSON_UNESCAPED_UNICODE);')" '[{"aps":{"content-available":1,"alert":{"title":"A","body":"hat einen Termin eingetragen."},"sound":"default","mutable-content":1},"pack":7,"by":1,"kind":"termine","ref":"evt_9","say":"event_new"},"-","rep_2","tagebuch",{"aps":{"content-available":1},"pack":7,"by":1},{"aps":{"alert":{"title":"T","body":"B"},"sound":"default","interruption-level":"time-sensitive"},"kind":"entlaufen","pack":7}]'
check "Besitzer:innen bekommen Alltag und Berichte vorgegeben" "$(mem $ANNA_ID 'implode(",", $m["notifyWanted"])')" "termine,gesundheit,tagebuch,notfall,alltag,bericht"

echo "10. Kurze Einladungslinks: ein Geheimnis hinter dem „#“, der Server bekommt nur Kennung und verschlossenen Schlüssel"
KURZ_L=$(php -r 'echo rtrim(strtr(base64_encode(random_bytes(32)), "+/", "-_"), "=");')
KURZ_K=$(php -r 'echo rtrim(strtr(base64_encode(random_bytes(60)), "+/", "-_"), "=");')
check "Einladen mit Kennung: nur der Pfad kommt zurück" "$(api "$A" 'pack.php?action=invite' '{"pack":'"$PACK_A"',"role":"sitter","lookup":"'"$KURZ_L"'","sealedKey":"'"$KURZ_K"'"}' | j '$d["url"]')" "https://thisdog.app/rudel/"
J4="$T/gina.txt"
gina() { if [ -n "${2:-}" ]; then curl -sg -b "$J4" -c "$J4" -H "Content-Type: application/json" -d "$2" "http://127.0.0.1:$PORT/api/$1"; else curl -sg -b "$J4" -c "$J4" "http://127.0.0.1:$PORT/api/$1"; fi; }
gina 'auth.php?action=start' '{}' > /dev/null
check "Beitreten mit der Kennung bringt den verschlossenen Schlüssel" "$(gina 'pack.php?action=join' '{"invite":"'"$KURZ_L"'"}' | j '($d["pack"] ?? $d["error"]) . " " . (($d["sealedKey"] ?? "") === "'"$KURZ_K"'" ? "schlüssel" : "ohne")')" "$PACK_A schlüssel"
check "In der Datenbank steht die Kennung nur als Hash" "$(php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; echo db()->query("SELECT COUNT(*) FROM pack_invites WHERE token_hash = \"'"$KURZ_L"'\"")->fetchColumn(), " ", db()->query("SELECT COUNT(*) FROM pack_invites WHERE token_hash = \"" . secret_hash("'"$KURZ_L"'") . "\"")->fetchColumn();')" "0 1"
check "Alte Links ohne Kennung gibt es weiter" "$(api "$A" 'pack.php?action=invite' '{"pack":'"$PACK_A"',"role":"sitter"}' | j 'preg_match("~/rudel/[A-Za-z0-9_-]{32}$~", $d["url"]) ? "alt" : $d["url"]')" "alt"
check "Zu kurze Kennung: altes Verfahren" "$(api "$A" 'pack.php?action=invite' '{"pack":'"$PACK_A"',"lookup":"kurz","sealedKey":"'"$KURZ_K"'"}' | j 'str_ends_with($d["url"], "/rudel/") ? "kurz" : "alt"')" "alt"
check "Die Seite für den kurzen Link antwortet" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/rudel.php") $(curl -s "http://127.0.0.1:$PORT/rudel.php" | grep -c 'id="kaputt" hidden')" "200 1"
F_L=$(php -r 'echo rtrim(strtr(base64_encode(random_bytes(32)), "+/", "-_"), "=");')
check "Freundes-Einladung kurz" "$(api "$A" 'friends.php?action=invite' '{"pack":'"$PACK_A"',"lookup":"'"$F_L"'","sealedKey":"'"$KURZ_K"'"}' | j '$d["url"]')" "https://thisdog.app/freund/"
check "…annehmen bringt den verschlossenen Schlüssel" "$(finn 'friends.php?action=accept' '{"pack":'"$OWN"',"invite":"'"$F_L"'"}' | j 'isset($d["friend"]) && ($d["sealedKey"] ?? "") === "'"$KURZ_K"'" ? "ok" : json_encode($d)')" "ok"

echo "11. Aktivität: zuletzt aktiv auf 15 Minuten genau, Cookie wird bei Verlängerung erneuert"
GINA_ID=$(gina 'pack.php?action=list' | j '$d["me"]')
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; $p = db(); $p->exec("UPDATE accounts SET last_seen_at = 1000 WHERE id = '"$GINA_ID"'"); $p->exec("UPDATE sessions SET last_seen_at = 1000 WHERE account_id = '"$GINA_ID"'");'
gina "sync.php?action=pull&since=0&pack=$PACK_A" > /dev/null
check "Abgleichen zählt als Aktivität" "$(php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; echo time() - (int) db()->query("SELECT last_seen_at FROM accounts WHERE id = '"$GINA_ID"'")->fetchColumn() < 60 ? "jetzt" : "alt";')" "jetzt"
check "…und steht im Rudel" "$(api "$A" 'pack.php?action=list' | j '(fn($m) => time() - ($m["lastSeenAt"] ?? 0) < 60 ? "jetzt" : "alt")(array_values(array_filter(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$PACK_A"'))[0]["members"], fn($m) => $m["id"] == '"$GINA_ID"'))[0])')" "jetzt"
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; db()->exec("UPDATE sessions SET expires_at = " . (time() + 30 * 86400) . " WHERE account_id = '"$GINA_ID"'");'
check "Bald ablaufende Sitzung: neuer Ablauf und erneuertes Cookie" "$(curl -s -D - -o /dev/null -b "$J4" -c "$J4" "http://127.0.0.1:$PORT/api/pack.php?action=list" | grep -ci "set-cookie: stella_session") $(php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; echo (int) db()->query("SELECT expires_at FROM sessions WHERE account_id = '"$GINA_ID"'")->fetchColumn() - time() > 170 * 86400 ? "verlängert" : "alt";')" "1 verlängert"
check "Frische Sitzung: kein neues Cookie bei jeder Anfrage" "$(curl -s -D - -o /dev/null -b "$J4" -c "$J4" "http://127.0.0.1:$PORT/api/pack.php?action=list" | grep -ci "set-cookie: stella_session")" "0"

echo "12. Versorgung: Hundesitter höchstens 12 neue Einträge am Tag; Ratengrenzen über eine Stunde zählen wirklich"
VIEL=$(php -r '$r = []; for ($i = 0; $i < 13; $i++) $r[] = ["kind" => "care", "id" => "2026-11-13_futter_x$i", "updatedAt" => 9500, "payload" => ["what" => "futter"]]; echo json_encode(["records" => $r, "since" => 0]);')
check "Sitter: 12 gespeichert, der 13. abgelehnt und als Grabstein zurück" "$(finn "sync.php?action=push&pack=$PACK_A" "$VIEL" | j '$d["stored"] . " " . ($d["refused"] ?? 0) . " " . count(array_filter($d["records"], fn($r) => $r["kind"] === "care" && str_starts_with($r["id"], "2026-11-13_futter_x") && $r["payload"] === null))')" "12 1 1"
check "Besitzer:innen sind nicht begrenzt" "$(api "$A" "sync.php?action=push&pack=$PACK_A" "$(echo "$VIEL" | sed 's/futter_x/futter_a/g')" | j '$d["stored"]')" "13"
check "Ratengrenze „am Tag“ gilt je Kalendertag (Ortszeit), „je Stunde“ je Stunde" "$(php -r 'require "'"$ROOT"'/public/api/lib.php"; $t = mktime(0, 0, 0, 3, 10, 2027); echo json_encode([rate_key("x", "ip", 86400, $t + 3600)[0] === rate_key("x", "ip", 86400, $t + 23 * 3600)[0], rate_key("x", "ip", 86400, $t - 60)[0] === rate_key("x", "ip", 86400, $t + 60)[0], rate_key("x", "ip", 3600, $t + 3600)[0] === rate_key("x", "ip", 3600, $t + 5 * 3600)[0]]);')" "[true,false,false]"
check "Füttern meldet höchstens einmal in 30 Minuten" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; echo json_encode([rate_ok("alltag_push_test_'"$$"'", 1, 1800, false), rate_ok("alltag_push_test_'"$$"'", 1, 1800, false)]);')" "[true,false]"

grep -i "fatal\|warning" "$T/server.log" | head -3
[ $FAIL -eq 0 ] && echo "Alles bestanden." || { echo "FEHLGESCHLAGEN"; exit 1; }
