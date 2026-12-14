#!/bin/bash
# Baut ThisDog für den App Store und lädt es zu TestFlight hoch (interne Tester: kein Beta-Review, sofort verfügbar,
# sobald Apple den Bau verarbeitet hat – meist 10–30 Minuten).
#
# Signiert automatisch mit Apple-Distributionszertifikat und App-Store-Profilen (alle Ziele inklusive Watch). Neue oder
# fehlende Profile holt xcodebuild selbst – mit dem App-Store-Connect-API-Schlüssel aus ~/.appstoreconnect/
# (AuthKey_<ID>.p8 und eine Datei issuer mit der Issuer-ID). Derselbe Schlüssel lädt hoch, ohne Passwort.
#
# Voraussetzungen, die das Skript nicht schaffen kann:
#   - Der App-Eintrag in App Store Connect (Bundle-ID app.thisDog) – anlegen geht nur im Browser.
#   - Eine Baunummer (CURRENT_PROJECT_VERSION in project.yml), die es für diese Version dort noch nicht gibt.
#
# Aufruf: scripts/testflight.sh           → archivieren und hochladen
#         scripts/testflight.sh --probe   → nur archivieren und ein App-Store-Paket lokal ablegen (build/testflight/)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PROBE=0
[ "${1:-}" = "--probe" ] && PROBE=1

SCHLUESSEL=$(ls "$HOME"/.appstoreconnect/AuthKey_*.p8 2>/dev/null | head -1)
[ -n "$SCHLUESSEL" ] && [ -s "$HOME/.appstoreconnect/issuer" ] || {
  echo "ABBRUCH: API-Schlüssel fehlt (~/.appstoreconnect/AuthKey_<ID>.p8 und issuer)."; exit 1; }
KEY_ID=$(basename "$SCHLUESSEL" .p8); KEY_ID=${KEY_ID#AuthKey_}
ISSUER=$(tr -d '[:space:]' < "$HOME/.appstoreconnect/issuer")
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$SCHLUESSEL" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")

# Ein Bau soll zu einem Stand im Repository gehören: Was hochgeht, muss committet sein.
if [ $PROBE -eq 0 ] && [ -n "$(git status --porcelain -- . 2>/dev/null)" ]; then
  echo "ABBRUCH: Ungespeicherte Änderungen in ios/. Erst committen, dann hochladen."; exit 1
fi

[ -f scripts/lokal.env ] && . scripts/lokal.env
if [ -n "${SIGN_KEYCHAIN:-}" ] && [ -r "${SIGN_KEYCHAIN_PASSWORD_FILE:-}" ]; then
  security unlock-keychain -p "$(cat "$SIGN_KEYCHAIN_PASSWORD_FILE")" "$SIGN_KEYCHAIN" || exit 1
fi

OUT=build/testflight
rm -rf "$OUT"; mkdir -p "$OUT"
xcodegen -q || exit 1
echo "Archiviere …"
xcodebuild archive -project ThisDog.xcodeproj -scheme ThisDog -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$OUT/ThisDog.xcarchive" -derivedDataPath build/testflight-dd "${AUTH[@]}" > "$OUT/archiv.log" 2>&1
rc=$?
grep -E "error:" "$OUT/archiv.log" | grep -v "exit code 0" | sort -u | head -5
[ $rc -eq 0 ] || { echo "ABBRUCH: Archivieren fehlgeschlagen ($OUT/archiv.log)"; exit 1; }

INFO="$OUT/ThisDog.xcarchive/Products/Applications/ThisDog.app/Info.plist"
VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$INFO")
BAU=$(plutil -extract CFBundleVersion raw -o - "$INFO")
# Ohne Manifest beanstandet App Store Connect den Upload – lieber hier schon anhalten.
for m in ThisDog.app ThisDog.app/PlugIns/ThisDogWidgets.appex ThisDog.app/PlugIns/ThisDogNotifications.appex; do
  [ -f "$OUT/ThisDog.xcarchive/Products/Applications/$m/PrivacyInfo.xcprivacy" ] || { echo "ABBRUCH: PrivacyInfo.xcprivacy fehlt in $m"; exit 1; }
done

ZIEL=upload; [ $PROBE -eq 1 ] && ZIEL=export
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$ZIEL</string>
	<key>teamID</key><string>Z42VKTJ79H</string>
	<key>signingStyle</key><string>automatic</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><false/>
</dict></plist>
PLIST
echo "$([ $PROBE -eq 1 ] && echo "Exportiere lokal" || echo "Lade hoch") – ThisDog $VERSION ($BAU) …"
# Nur Systemprogramme im Suchpfad: Xcode ruft /usr/bin/rsync, das für die Gegenseite „rsync“ über den Suchpfad startet.
# Steht dort ein Homebrew-rsync (3.x), kennt es Xcodes Optionen nicht, und der Export bricht mit „Copy failed“ ab.
EXPORT=$(mktemp -d "${TMPDIR:-/tmp}/thisdog-testflight.XXXXXX")
PATH="/usr/bin:/bin:/usr/sbin:/sbin" xcodebuild -exportArchive -archivePath "$OUT/ThisDog.xcarchive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$EXPORT" "${AUTH[@]}" > "$OUT/export.log" 2>&1
rc=$?
[ $rc -eq 0 ] && { mkdir -p "$OUT/export"; cp -R "$EXPORT"/. "$OUT/export/"; }
rm -rf "$EXPORT"
grep -E "error:|ERROR" "$OUT/export.log" | sort -u | head -8
[ $rc -eq 0 ] || { echo "ABBRUCH: $([ $PROBE -eq 1 ] && echo Export || echo Hochladen) fehlgeschlagen ($OUT/export.log)"; exit 1; }

if [ $PROBE -eq 1 ]; then
  echo "Probe fertig: $OUT/export/ThisDog.ipa (ThisDog $VERSION, Bau $BAU) – nicht hochgeladen."
else
  echo "Hochgeladen: ThisDog $VERSION (Bau $BAU). In App Store Connect → TestFlight erscheint der Bau nach der Verarbeitung."
fi
