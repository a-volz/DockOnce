# Offizielle Releases

Quellcode und Veröffentlichungen liegen unter [a-volz/DockOnce](https://github.com/a-volz/DockOnce). Sparkle bezieht den Feed über [releases/latest/download/appcast.xml](https://github.com/a-volz/DockOnce/releases/latest/download/appcast.xml). Jedes stabile Release muss deshalb das vollständige ZIP und den signierten Feed enthalten. Der Feed zeigt auf ein versionsgebundenes ZIP. Die Versionshistorie bleibt in GitHub Releases erhalten.

## Voraussetzungen

- Developer-ID-Zertifikat mit privatem Schlüssel, Xcode-Teamzugang und ein passendes Notarisierungsprofil im Schlüsselbund.
- Sparkle-Schlüssel im Schlüsselbund unter dem Account `com.andreasvolz.DockOnce`. Den privaten Schlüssel separat verschlüsselt sichern und für spätere Releases beibehalten. Das Archivskript vergleicht den öffentlichen Schlüssel vor dem Build.
- GitHub CLI mit Schreibzugriff auf das Repository. Weder Apple-Zugangsdaten noch private Schlüssel gehören in Git.

## Ablauf

1. In `Scripts/project.py` die Marketingversion und die fortlaufende Buildnummer erhöhen. Mit `python3 Scripts/project.py` das Projekt neu erzeugen. Versionshinweise in `Releases/<Version>.md` anlegen.
2. `Scripts/test.sh` ausführen. Änderungen prüfen, committen und nach main pushen. Die Version unten ersetzen und einen unbenutzten Arbeitsordner wählen. `NOTARY_PROFILE` bezeichnet den Namen des lokalen Schlüsselbundprofils.
3. Archiv exportieren und bei Apple einreichen.

```sh
version=1.0.3
dest="work/release-$version"
Scripts/archive.sh "$dest"
xcrun notarytool submit "$dest/notary.zip" --keychain-profile "$NOTARY_PROFILE" --wait
```

4. Nur nach dem Status **Accepted** fortfahren. Das Paket-Skript heftet das Ticket an, prüft Gatekeeper und erzeugt das signierte ZIP mit dem signierten Feed und der Prüfsumme. Das ZIP aus dem Ordner assets auf einem Mac testen.

```sh
Scripts/package.sh "$dest"
git tag -a "v$version" -m "DockOnce $version"
git push origin "v$version"
gh release create "v$version" --repo a-volz/DockOnce --verify-tag --draft \
  --title "DockOnce $version" --notes-file "Releases/$version.md" \
  "$dest/assets/DockOnce-$version.zip" "$dest/assets/appcast.xml" "$dest/assets/SHA256SUMS" "$dest/assets/DockOnce-SMB-$version.tar.gz"
```

5. Den Entwurf und alle vier Dateien einschließlich des zugehörigen SMB-Quellarchivs prüfen. Stabile Version inklusive Feed gemeinsam veröffentlichen.

```sh
gh release edit "v$version" --repo a-volz/DockOnce --draft=false --latest
curl -fsSL https://github.com/a-volz/DockOnce/releases/latest/download/appcast.xml -o "$dest/online.xml"
cmp "$dest/assets/appcast.xml" "$dest/online.xml"
```

6. In der vorherigen offiziellen Version unter Einstellungen → Updates die Aktualisierung prüfen. Bei einem Wechsel des Mindestbetriebssystems zusätzlich einen kompatiblen Feed-Eintrag für ältere Systeme vorsehen. Nachträgliche Änderungen am ZIP oder Feed erfordern eine neue Signatur.
