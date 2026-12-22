<p align="center"><img src="Docs/AppIcon-256.png" width="116" alt="DockOnce"></p>

# DockOnce

DockOnce verbindet SMB-Freigaben bei der Anmeldung und nach Verbindungsabbrüchen. Die native Menüleisten-App läuft auf Intel-Macs und Apple Silicon ab macOS 15.

[DockOnce herunterladen](https://github.com/a-volz/DockOnce/releases/latest) · [Problem melden](https://github.com/a-volz/DockOnce/issues)

## Erste Schritte

1. Lade das ZIP aus dem aktuellen Release, entpacke es und verschiebe **DockOnce** in **Programme**. Starte die App von dort.
2. Wähle **Freigabe hinzufügen**. Erlaube den lokalen Netzwerkzugriff für die Bonjour-Suche. Alternativ gib eine Adresse wie `smb://nas.local/Team` ein.
3. Prüfe den Servernamen und wähle ein Konto oder den Gastzugang. Wenn du nur einen Server angegeben hast, kannst du mehrere Freigaben auswählen. Unter **Unterordner auswählen** öffnest du einen Ordner per Klick auf seinen Namen. Markiere die gewünschten Schnellzugriffe und bestätige mit **Übernehmen**. Der zuletzt markierte Ordner wird zum Standardordner. **Hinzufügen** speichert die Auswahl.
4. Über das Menüleistensymbol kannst du Ordner öffnen, die Verbindung trennen oder erneut herstellen. **Trennen** pausiert die Automatik für die Freigabe bis zur nächsten Anmeldung oder bis du sie wieder verbindest. Ein Auswurf im Finder kann eine erneute Verbindung auslösen.

Unter **Einstellungen** kannst du den Autostart und das Menüleistensymbol ausschalten. Öffne DockOnce erneut über „Programme“ oder Spotlight, um zu den Freigaben und zum Zahnrad zurückzukehren.

## Hintergrundbetrieb und Datenschutz

- Beim ersten Start versucht DockOnce, sich als Anmeldeobjekt einzurichten. macOS kann dafür eine Bestätigung verlangen. Das Beenden der App lässt bestehende Verbindungen bestehen.
- Verwende die Automatik nur in vertrauenswürdigen Netzwerken. Ein Bonjour-Name und das Gerätesymbol belegen die Identität des Servers nicht. Pausiere bei Bedarf alle automatischen Verbindungen.
- Passwörter werden im lokalen macOS-Schlüsselbund gespeichert. Die Konfigurationsdatei im App-Container enthält Server, Freigaben, Ordner und Kontoreferenzen. Die App hat keine eigene Telemetrie.
- Bei einem Netzverlust wartet DockOnce auf die Netzrückkehr. Weitere Versuche erfolgen mit wachsenden Abständen bis etwa fünf Minuten. Bei abgewiesenen Anmeldungen stoppt die App weitere automatische Versuche für das Konto. Sie erzwingt kein Auswerfen belegter Laufwerke.
- **Einstellungen → Updates** bietet eine manuelle Suche und optionale automatische Installation. Die automatische Suche ist im offiziellen Build voreingestellt. Dabei ruft Sparkle den signierten Update-Feed über GitHub ab.

## Entwicklung

Für den Build werden Xcode mit dem macOS-27-SDK und Swift 6 sowie ein eigenes Signierungsteam benötigt. Passe Team und Bundle-ID für eigene Builds an. Beim ersten Aufruf lädt das Buildskript Sparkle 2.10.0 und libsmb2 7.0.0 und prüft beide SHA-256-Prüfsummen.

```sh
swift test
Scripts/local.sh -allowProvisioningUpdates
Scripts/test.sh
```

Der lokale Build liegt in `Build/DockOnce.app`. Lokale Builds haben keinen öffentlichen Updatekanal. Die Auswahl nutzt [libsmb2 7.0.0](https://github.com/sahlberg/libsmb2/releases/tag/libsmb2-7.0.0) als dynamische Bibliothek. Der unveränderte Quellcode wird mit dem Release bereitgestellt. Das Einbinden übernimmt macOS über NetFS. Wenn ein Server keine Liste liefert, kann eine vollständige SMB-Adresse eingegeben werden.

[Release-Ablauf](Releases/README.md) · [Lizenzhinweise zu Sparkle](Resources/Sparkle-LICENSE.txt) · [libsmb2 (LGPL 2.1 oder neuer)](Resources/libsmb2-LICENSE.txt)
