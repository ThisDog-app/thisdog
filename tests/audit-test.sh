#!/bin/bash
# Stellt die Angriffe und Fehler aus dem Audit vom 14.11.2026 (Server) nach und prüft, dass sie nicht mehr gehen.
# Aufruf: tests/audit-test.sh – braucht php und curl; alles in einem Wegwerfordner.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); PORT=8099; FAIL=0
trap 'kill $SRV 2>/dev/null; rm -rf "$T"' EXIT
cat > "$T/config.php" <<PHP
<?php return ['DATA_DIR' => '$T/daten', 'APP_URL' => 'https://thisdog.app', 'NOTIFY_TO' => 'betrieb@example.org', 'PACK_QUOTA_MB' => 20];
PHP
mkdir -p "$T/daten"
export STELLA_CONFIG="$T/config.php"

ok()   { echo "  ✔ $1"; }
nein() { echo "  ✘ $1"; FAIL=1; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else nein "$1 (erwartet „$3“, war „$2“)"; fi; }

# Konten mit Sitzung, direkt angelegt: anna … hans (Sitzung „sitzung-<name>-0123456789“).
php -r '
  require "'"$ROOT"'/public/api/lib-pack.php";
  $pdo = db();
  foreach (["anna", "ben", "cleo", "dora", "emil", "fritz", "gina", "hans"] as $n) {
    $pdo->prepare("INSERT INTO accounts (email, created_at, last_seen_at) VALUES (?, ?, ?)")->execute(["$n@example.org", time(), time()]);
    $id = (int) $pdo->lastInsertId();
    $pdo->prepare("INSERT INTO sessions (token_hash, account_id, created_at, expires_at, last_seen_at) VALUES (?, ?, ?, ?, ?)")
        ->execute([secret_hash("sitzung-$n-0123456789"), $id, time(), time() + 3600, time()]);
  }'
# Wie in .user.ini: Fehler nicht in die Antwort (sonst stünde die Warnung zu großer Anfragen vor jedem Kopf).
TMPDIR="$T" php -d display_errors=0 -d display_startup_errors=0 -S 127.0.0.1:$PORT -t "$ROOT/public" > "$T/server.log" 2>&1 & SRV=$!
sleep 1
U="http://127.0.0.1:$PORT"
# api <name> <pfad> [rumpf]
api() { local c="Cookie: stella_session=sitzung-$1-0123456789"; if [ -n "${3:-}" ]; then curl -sg -H "$c" -H "Content-Type: application/json" -d "$3" "$U/api/$2"; else curl -sg -H "$c" "$U/api/$2"; fi; }
code() { local c="Cookie: stella_session=sitzung-$1-0123456789"; curl -sg -o /dev/null -w '%{http_code}' -H "$c" -H "Content-Type: application/json" ${3:+-d "$3"} "$U/api/$2"; }
j() { php -r '$d = json_decode(stream_get_contents(STDIN), true); echo '"$1"';'; }
sql() { php -r 'require $argv[1]; $s = db()->prepare($argv[2]); $s->execute(array_slice($argv, 3)); echo implode(",", array_map(fn($r) => implode("|", array_map(fn($v) => $v ?? "NULL", $r)), $s->fetchAll(PDO::FETCH_NUM)));' "$ROOT/public/api/lib-pack.php" "$@"; }
id() { sql "SELECT id FROM accounts WHERE email = ?" "$1@example.org"; }
secret() { local u; u=$(cat); echo "${u##*/rudel/}"; }
invite() { api "$1" "pack.php?action=invite" "$2" | j '$d["url"] ?? json_encode($d)' | secret; }
join() { api "$1" "pack.php?action=join" "{\"invite\":\"$2\"}" | j '$d["error"] ?? ($d["pack"] . ($d["already"] ? " schon" : ""))'; }

P=$(api anna "pack.php?action=list" | j '$d["packs"][0]["id"]')
api anna "pack.php?action=name" '{"pack":'"$P"',"name":"Anna"}' > /dev/null
ANNA=$(id anna); BEN=$(id ben); CLEO=$(id cleo); DORA=$(id dora); EMIL=$(id emil); FRITZ=$(id fritz); GINA=$(id gina); HANS=$(id hans)

echo "SRV-02 / S-09: Einladungen – einen Tag gültig, Entfernte kommen nicht zurück"
R=$(api anna "pack.php?action=invite" '{"pack":'"$P"',"role":"sitter"}')
check "Ein Link gilt einen Tag" "$(echo "$R" | j '($d["expiresAt"] / 1000 - time()) > 86000 && ($d["expiresAt"] / 1000 - time()) <= 86400 ? "1 Tag" : $d["expiresAt"]')" "1 Tag"
L1=$(echo "$R" | j '$d["url"]' | secret)
check "Ben tritt als Sitter bei" "$(join ben "$L1")" "$P"
sleep 1   # Ein Link aus derselben Sekunde wie das Entfernen gilt als neuer.
check "Anna entfernt Ben" "$(api anna "pack.php?action=remove" '{"pack":'"$P"',"member":'"$BEN"'}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "Ben kommt mit dem alten Link nicht wieder hinein" "$(join ben "$L1")" "invite_revoked"
check "…und liest nichts" "$(api ben "sync.php?action=pull&since=0&pack=$P" | j '$d["error"] ?? "liest"')" "not_a_member"
check "Der alte Link gilt für andere weiter (für mehrere gedacht)" "$(join hans "$L1")" "$P"
L2=$(invite anna '{"pack":'"$P"',"role":"owner"}')
check "Cleo tritt als Besitzerin bei" "$(join cleo "$L2")" "$P"
L3=$(invite cleo '{"pack":'"$P"',"role":"owner"}')
sleep 1
check "Anna entfernt Cleo" "$(api anna "pack.php?action=remove" '{"pack":'"$P"',"member":'"$CLEO"'}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
check "Cleo kommt mit ihrem eigenen Besitzer-Link nicht zurück (Übernahme des Hundes)" "$(join cleo "$L3")" "invite_revoked"
check "…und auch kein anderer: Ihre Links sind ungültig" "$(join dora "$L3")" "invite_revoked"
check "…Vorschau sagt dasselbe" "$(curl -s -H 'Content-Type: application/json' -d '{"invite":"'"$L3"'"}' "$U/api/pack.php?action=peek" | j '$d["error"]')" "invite_revoked"
sleep 1
L4=$(invite anna '{"pack":'"$P"',"role":"sitter"}')
check "Ein neuer Link nach dem Entfernen holt Ben wieder herein" "$(join ben "$L4")" "$P"
api anna "pack.php?action=role" '{"pack":'"$P"',"member":'"$BEN"',"role":"owner"}' > /dev/null
L5=$(invite ben '{"pack":'"$P"',"role":"sitter"}')
api anna "pack.php?action=role" '{"pack":'"$P"',"member":'"$BEN"',"role":"sitter"}' > /dev/null
check "Ein Link gilt nicht mehr, wenn die Person, die ihn erstellt hat, nicht mehr Besitzer:in ist" "$(join emil "$L5")" "invite_revoked"

echo "S-04: Vorschau vor dem Beitreten"
L6=$(invite anna '{"pack":'"$P"',"role":"sitter","from":"2026-01-01","until":"2099-12-31"}')
check "Vorschau ohne Anmeldung: wer, als was, wann – ohne Schlüssel, ohne Beitritt" "$(curl -s -H 'Content-Type: application/json' -d '{"invite":"'"$L6"'"}' "$U/api/pack.php?action=peek" | j '$d["invitedBy"] . " " . $d["role"] . " " . $d["from"] . "-" . $d["until"] . " " . $d["members"] . " " . (array_key_exists("sealedKey", $d) ? "SCHLÜSSEL" : "ohne") . " " . json_encode($d["already"])')" "Anna sitter 2026-01-01-2099-12-31 3 ohne false"
check "Unbekannter Link: 404" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"invite":"gibt-es-nicht-0123456789"}' "$U/api/pack.php?action=peek")" "404"

echo "SRV-04 / L12 / SRV-09: Betreuungsbeginn"
SPAETER=$(date -v+10d +%F)
L7=$(invite anna '{"pack":'"$P"',"role":"sitter","from":"'"$SPAETER"'","until":"2099-12-31"}')
check "Dora tritt bei, die Betreuung beginnt später" "$(api dora "pack.php?action=join" '{"invite":"'"$L7"'"}' | j '$d["pack"] . " " . ($d["startsOn"] ?? "sofort")')" "$P $SPAETER"
check "Vor Beginn kein Abholen: 403 not_started mit Datum" "$(code dora "sync.php?action=pull&since=0&pack=$P") $(api dora "sync.php?action=pull&since=0&pack=$P" | j '$d["error"] . " " . $d["from"]')" "403 not_started $SPAETER"
check "…und kein Abliefern" "$(api dora "sync.php?action=push&pack=$P" '{"records":[{"kind":"event","id":"evt_dora","updatedAt":1000,"payload":{"t":1}}]}' | j '$d["error"] ?? $d["stored"]')" "not_started"
check "In der Liste: nicht unter packs, sondern unter upcoming" "$(api dora "pack.php?action=list" | j 'json_encode([in_array('"$P"', array_column($d["packs"], "id")), array_column($d["upcoming"], "from", "id")['"$P"'] ?? null])')" "[false,\"$SPAETER\"]"
check "…und dafür kein leeres eigenes Rudel" "$(api dora "pack.php?action=list" | j 'count($d["packs"])')" "0"
check "Keine Mitteilungen vor Beginn, auch kein stilles Wecken" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; $p = db(); echo json_encode([isset(pack_notify_map($p, '"$P"')['"$DORA"']), in_array('"$DORA"', active_member_ids($p, '"$P"'))]);')" "[false,false]"
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; db()->prepare("UPDATE pack_members SET access_from = NULL, access_until = ? WHERE pack_id = ? AND account_id = ?")->execute([date("Y-m-d", time() - 5 * 86400), '"$P"', '"$HANS"']);'
check "Abgelaufene Hundesitter bekommen nichts mehr, auch bevor sie selbst fragen" "$(php -r 'require "'"$ROOT"'/public/api/lib-push.php"; $p = db(); echo json_encode([isset(pack_notify_map($p, '"$P"')['"$HANS"']), in_array('"$HANS"', active_member_ids($p, '"$P"'))]);')" "[false,false]"
check "Wer erst später betreut, darf vorher gehen" "$(api dora "pack.php?action=leave" '{"pack":'"$P"'}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"

echo "L03 / L04: Zeitraum nur für Hundesitter"
check "Ein Ende für die Besitzerin selbst geht nicht" "$(api anna "pack.php?action=access" '{"pack":'"$P"',"member":'"$ANNA"',"from":null,"until":"2026-01-01"}' | j '$d["error"] ?? "gesetzt"')" "not_sitter"
api anna "pack.php?action=access" '{"pack":'"$P"',"member":'"$BEN"',"from":"2026-01-01","until":"2099-12-04"}' > /dev/null
api anna "pack.php?action=role" '{"pack":'"$P"',"member":'"$BEN"',"role":"owner"}' > /dev/null
check "Beförderung löscht den Zeitraum" "$(sql "SELECT role, access_from, access_until FROM pack_members WHERE pack_id = ? AND account_id = ?" "$P" "$BEN")" "owner|NULL|NULL"
check "…und Besitzer:innen lässt sich keiner setzen" "$(api anna "pack.php?action=access" '{"pack":'"$P"',"member":'"$BEN"',"from":null,"until":"2026-01-01"}' | j '$d["error"] ?? "gesetzt"')" "not_sitter"
api anna "pack.php?action=role" '{"pack":'"$P"',"member":'"$BEN"',"role":"sitter"}' > /dev/null

echo "SRV-05: Notfallpass – Sitter:innen melden nur „vermisst“"
api anna "emergency.php?action=publish" '{"pack":'"$P"',"card":{"name":"Stella","ownerPhone":"+43 1 111","note":"lieb"}}' > /dev/null
api ben "emergency.php?action=publish" '{"pack":'"$P"',"card":{"name":"Fake","ownerPhone":"+43 999 666","note":"ruf an","lostSince":"2026-11-14T10:00","lostWhere":"Augarten"}}' > /dev/null
check "Telefonnummer, Name und Hinweis bleiben, „vermisst“ kommt an" "$(sql "SELECT payload FROM emergency_cards WHERE pack_id = ?" "$P" | j '$d["name"] . "|" . $d["ownerPhone"] . "|" . $d["note"] . "|" . $d["lostWhere"]')" "Stella|+43 1 111|lieb|Augarten"
check "Sperren dürfen Sitter:innen nicht" "$(code ben "emergency.php?action=revoke" '{"pack":'"$P"'}')" "403"
api anna "emergency.php?action=revoke" '{"pack":'"$P"'}' > /dev/null
check "Ohne Pass legen Sitter:innen keinen an" "$(api ben "emergency.php?action=publish" '{"pack":'"$P"',"card":{"name":"Fake","ownerPhone":"+43 999"}}' | j '$d["error"] ?? "angelegt"')" "not_owner"

echo "SRV-08: Freundschaften und Versiegeln nur für Besitzer:innen"
check "Sitter:innen laden keine Freunde ein" "$(api ben "friends.php?action=invite" '{"pack":'"$P"'}' | j '$d["error"] ?? "eingeladen"')" "not_owner"
check "…nimmt keine an" "$(api ben "friends.php?action=accept" '{"pack":'"$P"',"invite":"irgendwas-0123456789-abc"}' | j '$d["error"] ?? "angenommen"')" "not_owner"
check "…beendet keine" "$(api ben "friends.php?action=remove" '{"pack":'"$P"',"friend":1}' | j '$d["error"] ?? "beendet"')" "not_owner"
check "…versiegelt das Rudel nicht" "$(api ben "pack.php?action=seal" '{"pack":'"$P"'}' | j '($d["error"] ?? "-") . " " . json_encode($d["granted"])')" "not_owner false"
check "Standort senden darf er" "$(api ben "friends.php?action=position" '{"pack":'"$P"',"started":1,"blobs":[]}' | j 'json_encode($d["ok"] ?? $d["error"])')" "true"
FI=$(api anna "friends.php?action=invite" '{"pack":'"$P"'}' | j '$d["url"]')
check "SRV-33: Freundes-Einladung steht nur als Hash in der Datenbank" "$(sql "SELECT COUNT(*) FROM friend_invites WHERE secret = ?" "${FI##*/freund/}") $(sql "SELECT COUNT(*) FROM friend_invites WHERE length(secret) = 64")" "0 1"

echo "SRV-06 / L05: Letzte Besitzer:in – kein automatisches Befördern, stattdessen übertragen"
E=$(api emil "pack.php?action=create" '{}' | j '$d["pack"]')
api emil "pack.php?action=scope" '{"pack":'"$E"',"scope":"limited"}' > /dev/null
join gina "$(invite emil '{"pack":'"$E"',"role":"sitter"}')" > /dev/null
check "Emil geht als letzter Besitzer: Rudel bleibt ohne Besitzer:in" "$(api emil "pack.php?action=leave" '{"pack":'"$E"'}' | j 'json_encode([$d["packRemoved"], $d["ownerless"]])')" "[false,true]"
check "…Gina bleibt Hundesitterin mit „nur das Nötige“" "$(sql "SELECT role FROM pack_members WHERE pack_id = ?" "$E") $(api gina "pack.php?action=list" | j 'json_encode(array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$E"'))[0]["ownerless"])')" "sitter true"
F=$(api fritz "pack.php?action=create" '{}' | j '$d["pack"]')
join gina "$(invite fritz '{"pack":'"$F"',"role":"sitter","from":"2026-01-01","until":"2099-01-01"}')" > /dev/null
check "Übertragen: Fritz geht und macht Gina zur Besitzerin (Zeitraum weg)" "$(api fritz "pack.php?action=leave" '{"pack":'"$F"',"transferTo":'"$GINA"'}' | j 'json_encode($d["ownerless"])') $(sql "SELECT role, access_until FROM pack_members WHERE pack_id = ?" "$F")" "false owner|NULL"
check "Übertragen an Nicht-Mitglied: nichts passiert" "$(api gina "pack.php?action=leave" '{"pack":'"$F"',"transferTo":'"$ANNA"'}' | j '$d["error"] ?? "gegangen"') $(sql "SELECT COUNT(*) FROM pack_members WHERE pack_id = ?" "$F")" "not_a_member 1"
G=$(api fritz "pack.php?action=create" '{}' | j '$d["pack"]')
join hans "$(invite fritz '{"pack":'"$G"',"role":"sitter"}')" > /dev/null
api hans "sync.php?action=push&pack=$G" '{"records":[{"kind":"walk","id":"walk_hans","updatedAt":1000,"payload":{"m":1}}]}' > /dev/null
api fritz "sync.php?action=push&pack=$G" '{"records":[{"kind":"walk","id":"walk_fritz","updatedAt":1000,"payload":{"m":2}}]}' > /dev/null
check "Konto löschen mit Übertragung: Hans wird Besitzer" "$(api fritz "auth.php?action=delete" '{"transfer":{"'"$G"'":'"$HANS"'}}' | j 'json_encode($d["ok"] ?? $d)') $(sql "SELECT role FROM pack_members WHERE pack_id = ?" "$G")" "true owner"
check "L25: Was das gelöschte Konto schrieb, steht als „by: 0“ da, nicht als „ohne Autor“" "$(api hans "sync.php?action=pull&since=0&pack=$G" | j 'implode(",", array_map(fn($r) => $r["id"] . "=" . json_encode($r["by"]), $d["records"]))')" "walk_hans=$HANS,walk_fritz=0"

echo "L02: Freigeben bringt vorher Verborgenes auf die Geräte"
api anna "pack.php?action=scope" '{"pack":'"$P"',"scope":"limited"}' > /dev/null
api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"vaccinations","id":"vac_1","updatedAt":1000,"payload":{"x":1}},{"kind":"event","id":"evt_l2","updatedAt":1000,"payload":{"x":1}}]}' > /dev/null
REV=$(api ben "sync.php?action=pull&since=0&pack=$P" | j '$d["rev"]')
check "Begrenzt: Ben sieht die Impfung nicht" "$(api ben "sync.php?action=pull&since=0&pack=$P" | j 'json_encode(in_array("vac_1", array_column($d["records"], "id")))')" "false"
api anna "pack.php?action=scope" '{"pack":'"$P"',"scope":"all"}' > /dev/null
check "Nach dem Freigeben kommt sie beim normalen Abholen ab seiner Revision" "$(api ben "sync.php?action=pull&since=$REV&pack=$P" | j 'json_encode(in_array("vac_1", array_column($d["records"], "id")))')" "true"

echo "L01 / L07 / L41: Was nicht gespeichert wird, meldet der Server"
api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"event","id":"evt_uhr","updatedAt":5000,"payload":{"t":"10:00"}}]}' > /dev/null
NOW=$(api anna "sync.php?action=pull&since=0&pack=$P" | j '$d["rev"]')
R=$(api ben "sync.php?action=push&pack=$P" '{"since":'"$NOW"',"records":[{"kind":"event","id":"evt_uhr","updatedAt":4000,"payload":{"t":"11:00"}}]}')
check "Ältere Fassung: abgelehnt als stale, die Serverfassung kommt mit" "$(echo "$R" | j '$d["stored"] . " " . $d["rejected"][0]["reason"] . " " . implode(",", array_map(fn($r) => $r["payload"]["t"], array_filter($d["records"], fn($r) => $r["id"] === "evt_uhr")))')" "0 stale 10:00"
LANG_TEXT=$(php -r 'echo str_repeat("x", 30000);')
check "Zu groß: too_large" "$(api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"event","id":"evt_lang","updatedAt":6000,"payload":{"t":"'"$LANG_TEXT"'"}}]}' | j '$d["stored"] . " " . $d["rejected"][0]["reason"]')" "0 too_large"
check "Unbekannte Art: unknown_kind" "$(api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"quatsch","id":"q","updatedAt":6000,"payload":{}}]}' | j '$d["rejected"][0]["reason"]')" "unknown_kind"
ZUKUNFT=$(php -r 'echo (int) (microtime(true) * 1000) + 3600 * 1000;')
check "Uhr geht vor: gespeichert, gekappter Stempel kommt zurück (adjusted)" "$(api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"event","id":"evt_vor","updatedAt":'"$ZUKUNFT"',"payload":{"t":1}}]}' | j '$d["stored"] . " " . ($d["adjusted"][0]["updatedAt"] < '"$ZUKUNFT"' - 3000000 ? "gekappt" : "nicht")')" "1 gekappt"
check "L49: „/“ zählt nicht doppelt gegen die Grenze" "$(api anna "sync.php?action=push&pack=$P" '{"records":[{"kind":"event","id":"evt_slash","updatedAt":6000,"payload":{"t":"'"$(php -r 'echo str_repeat("/", 20000);')"'"}}]}' | j '$d["stored"]')" "1"
api anna "pack.php?action=scope" '{"pack":'"$P"',"scope":"limited"}' > /dev/null
check "Verborgene Art von begrenzten Sitter:innen: hidden" "$(api ben "sync.php?action=push&pack=$P" '{"records":[{"kind":"notes","id":"n","updatedAt":6000,"payload":{"t":1}}]}' | j '$d["rejected"][0]["reason"]')" "hidden"
api anna "pack.php?action=scope" '{"pack":'"$P"',"scope":"all"}' > /dev/null

echo "SRV-03: Mengen – Sitter-Grenze, Seiten nach Größe, Speichergrenze je Rudel"
VIELE=$(php -r '$r = []; for ($i = 0; $i < 301; $i++) $r[] = ["kind" => "comment", "id" => "c_$i", "updatedAt" => 7000, "payload" => ["t" => $i]]; echo json_encode(["records" => $r]);')
check "Hundesitter: höchstens 300 neue Datensätze am Tag, der Rest als limit mit Grabstein" "$(api ben "sync.php?action=push&pack=$P" "$VIELE" | j '$d["stored"] . " " . ($d["refused"] ?? 0) . " " . implode(",", array_unique(array_column($d["rejected"] ?? [], "reason")))')" "300 1 limit"
STRECKE=$(php -r 'echo str_repeat("A", 160000);')
for k in 1 2; do
  BATCH=$(php -r '$r = []; for ($i = 0; $i < 30; $i++) $r[] = ["kind" => "walk", "id" => "walk_'"$k"'_$i", "updatedAt" => 8000, "payload" => ["p" => $argv[1]]]; echo json_encode(["records" => $r]);' "$STRECKE")
  echo "$BATCH" > "$T/batch.json"
  curl -s -H "Cookie: stella_session=sitzung-anna-0123456789" -H "Content-Type: application/json" --data-binary @"$T/batch.json" "$U/api/sync.php?action=push&pack=$P" > /dev/null
done
check "Eine Seite endet nach etwa 8 MB, mit more" "$(api anna "sync.php?action=pull&since=0&pack=$P" | j 'json_encode([$d["more"], count(array_filter($d["records"], fn($r) => $r["kind"] === "walk")) < 60])')" "[true,true]"
ALLE=$(php -r '$s = 0; $n = 0; do { $d = json_decode(file_get_contents("'"$U"'/api/sync.php?action=pull&pack='"$P"'&since=$s", false, stream_context_create(["http" => ["header" => "Cookie: stella_session=sitzung-anna-0123456789"]])), true); foreach ($d["records"] as $r) if ($r["kind"] === "walk" && str_starts_with($r["id"], "walk_")) $n++; $s = $d["rev"]; } while ($d["more"]); echo $n;')
check "…alle Seiten zusammen bringen alle 60 Runden" "$ALLE" "60"
Q=$(api hans "pack.php?action=create" '{}' | j '$d["pack"]')
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; db()->prepare("INSERT INTO pack_records (pack_id, kind, record_id, payload, updated_at, rev) VALUES (?, ?, ?, ?, 1, 1)")->execute(['"$Q"', "doc", "fuell", str_repeat("x", 20 * 1024 * 1024 - 1000)]);'
check "Rudel voll (Grenze hier 20 MB): neuer Datensatz quota, Löschen geht" "$(api hans "sync.php?action=push&pack=$Q" '{"records":[{"kind":"walk","id":"w","updatedAt":9000,"payload":{"p":"'"$(php -r 'echo str_repeat("A", 5000);')"'"}},{"kind":"doc","id":"fuell","updatedAt":9000,"payload":null}]}' | j '$d["rejected"][0]["reason"] . " " . $d["stored"]')" "quota 1"

echo "L06: Alles löschen – jeder Grabstein mit eigener Revision"
W=$(api cleo "pack.php?action=list" | j '$d["packs"][0]["id"]')
MASSE=$(php -r '$r = []; for ($i = 0; $i < 40; $i++) $r[] = ["kind" => "care", "id" => "c$i", "updatedAt" => 1000, "payload" => ["x" => 1]]; echo json_encode(["records" => $r]);')
api cleo "sync.php?action=push&pack=$W" "$MASSE" > /dev/null
api cleo "sync.php?action=wipe&pack=$W" '{}' > /dev/null
check "40 Grabsteine, 40 verschiedene Revisionen" "$(sql "SELECT COUNT(*), COUNT(DISTINCT rev) FROM pack_records WHERE pack_id = ? AND payload IS NULL" "$W")" "40|40"
php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; $p = db(); $p->prepare("UPDATE pack_records SET rev = 7 WHERE pack_id = ?")->execute(['"$W"']); db_unique_revs($p);'
check "Altlasten mit gemeinsamer Revision werden beim Umzug auseinandergezogen" "$(sql "SELECT COUNT(DISTINCT rev) FROM pack_records WHERE pack_id = ?" "$W")" "40"

echo "SRV-12 / SRV-13 / SRV-14: Gerätekennungen"
JAR="$T/geraet.txt"
dev() { curl -s -b "$JAR" -c "$JAR" -H "Content-Type: application/json" ${2:+-d "$2"} "$U/api/$1"; }
dev 'auth.php?action=start' '{}' > /dev/null
T1=$(printf 'a%.0s' $(seq 1 64)); T2=$(printf 'b%.0s' $(seq 1 64)); T3=$(printf 'c%.0s' $(seq 1 64))
dev 'push.php?action=register' '{"token":"'"$T1"'","environment":"sandbox"}' > /dev/null
check "Registriert" "$(sql "SELECT COUNT(*) FROM push_devices WHERE token = ?" "$T1")" "1"
dev 'auth.php?action=logout' '{}' > /dev/null
check "Abmelden trägt die Kennung dieser Sitzung aus" "$(sql "SELECT COUNT(*) FROM push_devices WHERE token = ?" "$T1")" "0"
api ben 'push.php?action=register' '{"token":"'"$T2"'","environment":"sandbox"}' > /dev/null
check "Austragen ohne Sitzung geht nicht" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"token":"'"$T2"'"}' "$U/api/push.php?action=unregister") $(sql "SELECT COUNT(*) FROM push_devices WHERE token = ?" "$T2")" "401 1"
api anna 'push.php?action=unregister' '{"token":"'"$T2"'"}' > /dev/null
check "…und fremde Kennungen bleiben" "$(sql "SELECT COUNT(*) FROM push_devices WHERE token = ?" "$T2")" "1"
check "Live-Aktivität nur an eigene, dafür registrierte Kennungen" "$(api anna 'push.php?action=live_start' '{"token":"'"$T2"'","state":{}}' | j '$d["error"] ?? "gesendet"')" "unknown_token"
api anna 'push.php?action=register' '{"token":"'"$T3"'","environment":"sandbox","kind":"liveStart"}' > /dev/null
check "…eine eigene geht (ohne APNs: nicht eingerichtet)" "$(api anna 'push.php?action=live_start' '{"token":"'"$T3"'","state":{}}' | j 'json_encode($d["configured"] ?? $d)')" "false"
check "Push-to-Start-Kennungen bekommen keine Rudel-Mitteilungen" "$(sql "SELECT platform FROM push_devices WHERE token = ?" "$T3")" "apns-live"

echo "SRV-15: Ratengrenzen zählen auch bei gleichzeitigen Anfragen genau"
PIDS=""
for i in $(seq 1 40); do php -r 'require "'"$ROOT"'/public/api/lib.php"; echo rate_ok("parallel", 10, 3600, false) ? "1\n" : "0\n";' >> "$T/par" & PIDS="$PIDS $!"; done
wait $PIDS
check "40 gleichzeitig, Grenze 10: genau 10 durch" "$(grep -c 1 "$T/par")" "10"

echo "SRV-17 / SRV-18 / SRV-19: Herkunft, Fehlerausgabe, Typen"
check "localhost gilt im Betrieb als fremde Herkunft" "$(php -r '$_SERVER["REMOTE_ADDR"] = "203.0.113.5"; $_SERVER["HTTP_HOST"] = "thisdog.app"; $_SERVER["HTTP_ORIGIN"] = "http://localhost:3000"; require "'"$ROOT"'/public/api/lib.php"; guard_origin(); echo "durch";')" '{"error":"origin_not_allowed"}'
check "…auf dem Entwicklungsrechner erlaubt" "$(php -r '$_SERVER["REMOTE_ADDR"] = "127.0.0.1"; $_SERVER["HTTP_HOST"] = "localhost:8080"; $_SERVER["HTTP_ORIGIN"] = "http://localhost:3000"; require "'"$ROOT"'/public/api/lib.php"; guard_origin(); echo "durch";')" "durch"
check "Fehler stehen nicht in der Antwort (display_errors aus)" "$(php -r 'require "'"$ROOT"'/public/api/lib.php"; echo ini_get("display_errors");')" "0"
check "Name als Liste: 422 statt „Array“" "$(code anna "pack.php?action=name" '{"pack":'"$P"',"name":["x"]}') $(api anna "pack.php?action=list" | j 'implode(",", array_column($d["packs"][0]["members"], "name"))' | grep -c Array)" "422 0"
check "Support mit Liste als Adresse: 422" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"kind":"frage","email":["a@b.de"],"text":"Hallo zusammen"}' "$U/api/support.php")" "422"
check "Zu großer Rumpf: 413 JSON statt leerer Anfrage" "$(head -c 9000000 /dev/zero | tr '\0' 'x' | curl -s -H 'Content-Type: application/json' --data-binary @- "$U/api/sync.php?action=push" | j '$d["error"] ?? "?"')" "too_large"

echo "SRV-20 / SRV-35: Adressen"
curl -s -H 'Content-Type: application/json' -d '{"email":"neu@example.org"}' "$U/api/auth.php?action=request" > /dev/null
JN="$T/neu.txt"
curl -s -b "$JN" -c "$JN" -H 'Content-Type: application/json' -d '{}' "$U/api/auth.php?action=start" > /dev/null
CN=$(curl -s -b "$JN" -c "$JN" -H 'Content-Type: application/json' -d '{"email":"Neu@Example.org","app":true}' "$U/api/auth.php?action=request" | j '$d["devCode"] ?? "kein Code"')
curl -s -b "$JN" -c "$JN" -H 'Content-Type: application/json' -d '{"email":"neu@example.org","code":"'"$CN"'"}' "$U/api/auth.php?action=code" > /dev/null
check "Ein nur angefordertes Konto hält die Adresse nicht fest: sie hängt am Gerätekonto" "$(curl -s -b "$JN" "$U/api/auth.php?action=me" | j '$d["email"]') $(sql "SELECT COUNT(*) FROM accounts WHERE lower(email) = 'neu@example.org'")" "neu@example.org 1"
curl -s -H 'Content-Type: application/json' -d '{"email":"ANNA@example.org"}' "$U/api/auth.php?action=request" > /dev/null
check "Groß geschrieben ist dieselbe Adresse (kein zweites Konto)" "$(sql "SELECT COUNT(*) FROM accounts WHERE lower(email) = 'anna@example.org'")" "1"

echo "SRV-21 / SRV-40: Was Mitglieder voneinander sehen"
check "Hundesitter:innen sehen nicht, wann wer aktiv war; Besitzer:innen schon" "$(api ben "pack.php?action=list" | j 'json_encode(array_key_exists("lastSeenAt", array_values(array_filter($d["packs"], fn($p) => $p["id"] == '"$P"'))[0]["members"][0]))') $(api anna "pack.php?action=list" | j 'json_encode(array_key_exists("lastSeenAt", $d["packs"][0]["members"][0]))')" "false true"
check "Richtungszeichen fliegen aus dem Namen" "$(api ben "pack.php?action=name" '{"pack":'"$P"',"name":"Ben‮oJ"}' | j 'implode(",", array_column($d["members"], "name"))' | grep -c $'‮')" "0"

echo "SRV-10: Mails ohne Anmeldung"
for i in 1 2; do curl -s -H 'Content-Type: application/json' -d '{"kind":"frage","email":"fremd@example.net","text":"Hallo zusammen '"$i"'"}' "$U/api/support.php" > /dev/null; done
check "Bestätigung an eine fremde Adresse höchstens einmal am Tag" "$(grep -c '^\[.*\] an fremd@example.net' "$T/daten/mail-dev.log")" "1"
for i in 1 2 3; do curl -s -H 'Content-Type: application/json' -d '{}' "$U/api/auth.php?action=start" > /dev/null; done
check "Neue Gerätekonten: höchstens eine Mail am Tag an den Betreiber" "$(grep -c 'Betreff: Neue Gerätekonten' "$T/daten/mail-dev.log")" "1"

echo "SRV-27: Umzüge sind wiederholbar"
check "Version 26; zurückgesetzt auf 4 läuft alles noch einmal ohne Fehler durch" "$(php -r 'require "'"$ROOT"'/public/api/lib-pack.php"; $p = db(); echo $p->query("PRAGMA user_version")->fetchColumn(); $p->exec("PRAGMA user_version = 4"); db_migrate($p); echo " ", $p->query("PRAGMA user_version")->fetchColumn(), " ", $p->query("SELECT COUNT(*) FROM pack_members")->fetchColumn() > 0 ? "Daten da" : "leer";' 2>&1)" "26 26 Daten da"

echo "Webseiten und Dateien (SRV-11, SRV-25, SRV-31, SRV-32, S-11)"
check "Anmeldelink im Browser führt auf die Bestätigungsseite, Geheimnis hinter dem #" "$(curl -s -o /dev/null -w '%{redirect_url}' "$U/api/auth.php?action=verify&t=gibtsnicht0123456789" | sed 's/#.*/#…/')" "https://thisdog.app/anmelden.php#…"
check "Bestätigungsseite antwortet" "$(curl -s -o /dev/null -w '%{http_code}' "$U/anmelden.php") $(curl -s "$U/anmelden.php" | grep -c 'id=\"los\"')" "200 1"
check "Kartenskript der Admin-Seite nur mit Prüfsumme" "$(grep -c 'maplibre-gl.js" integrity="sha384-' "$ROOT/public/admin-orte.php")" "1"
check "Seiten mit eigener CSP" "$(curl -s -D - -o /dev/null "$U/rudel.php" | grep -ci "content-security-policy: default-src 'self'") $(curl -s -D - -o /dev/null "$U/notfall.php" | grep -ci "content-security-policy: default-src 'self'")" "1 1"
check "Fotos nur einen Tag im Zwischenspeicher" "$(grep -c "max-age=86400'" "$ROOT/public/api/photo.php")" "1"
check "App Links vertrauen dem Debug-Schlüssel nicht" "$(grep -c 'B1:8E:CB' "$ROOT/public/.well-known/assetlinks.json")" "0"
check "Kein „Knopf“ im Bereich Server und Webseiten" "$(grep -rli 'knopf\|knöpf' "$ROOT/public" "$ROOT/tests" "$ROOT/README.md" "$ROOT/SECURITY.md" 2>/dev/null | grep -v audit-test.sh | wc -l | tr -d ' ')" "0"

grep -i "fatal\|warning" "$T/server.log" | grep -v "Content-Length" | head -5
[ $FAIL -eq 0 ] && echo "Alles bestanden." || { echo "FEHLGESCHLAGEN"; exit 1; }
