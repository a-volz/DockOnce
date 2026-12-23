<p align="center"><img src="Docs/AppIcon-256.png" width="116" alt="DockOnce"></p>

# DockOnce

DockOnce verbindet SMB-Freigaben bei der Anmeldung und nach Verbindungsabbrüchen. Die native Menüleisten-App läuft auf Intel-Macs und Apple Silicon ab macOS 15.

[DockOnce herunterladen](https://github.com/a-volz/DockOnce/releases/latest) · [Problem melden](https://github.com/a-volz/DockOnce/issues)

## Erste Schritte

1. Lade das ZIP aus dem aktuellen Release, entpacke es und verschiebe **DockOnce** in **Programme**. Starte die App von dort.
2. Wähle **Freigabe hinzufügen**. Erlaube den lokalen Netzwerkzugriff für die Bonjour-Suche. Alternativ gib eine Adresse wie `smb://nas.local/Team` ein.
3. Prüfe den Servernamen und wähle ein Konto oder den Gastzugang. Nach der Anmeldung kannst du mehrere Freigaben auswählen. **Hinzufügen und verbinden** speichert die Auswahl und verbindet die Freigaben.
4. In der Hauptansicht kannst du für jede Freigabe den Verbindungsaufbau beim Start und das automatische Wiederverbinden getrennt ein- und ausschalten.
5. **Bearbeiten** lädt mit dem Konto der ausgewählten Freigabe die sichtbaren SMB-Freigaben erneut. Bereits eingerichtete Freigaben sind markiert. Wähle weitere Freigaben aus und klicke auf **Speichern**. Jede Freigabe wird einzeln eingebunden.
6. Ein Linksklick auf das Menüleistensymbol öffnet das Hauptfenster. Per Rechtsklick kannst du Ordner öffnen, die Verbindung trennen oder erneut herstellen. **Trennen** pausiert die Automatik für die Freigabe bis zur nächsten Anmeldung oder bis du sie wieder verbindest. Ein Auswurf im Finder kann eine erneute Verbindung auslösen.
7. Ziehe eine verbundene Freigabe aus der Seitenleiste in den Finder. Bestätige beim ersten Ziehen den Lesezugriff auf die Freigabe und ziehe sie danach erneut. DockOnce merkt sich die Auswahl lokal.

Wenn eine zuvor verbundene Freigabe länger als acht Sekunden als nicht erreichbar erkannt wird, meldet DockOnce den Ausfall einmal ohne Ton. Bei Wiederverbindung verschwindet die Meldung. Nur nach einem gemeldeten Ausfall und automatischer Wiederverbindung folgt eine einmalige Erfolgsmeldung. Zum dauerhaften Anzeigen bis zum Schließen oder zur Wiederverbindung wähle in **Systemeinstellungen → Mitteilungen → DockOnce** die Option **Dauerhaft**. Beim Trennen in DockOnce bleibt die Meldung aus. Ein Auswurf im Finder kann als Verbindungsverlust erkannt werden.

Unter **Einstellungen** kannst du den Autostart und das Menüleistensymbol ausschalten. Öffne DockOnce erneut über „Programme“ oder Spotlight, um zu den Freigaben und zum Zahnrad zurückzukehren.

## Hintergrundbetrieb und Datenschutz

- Beim ersten Start versucht DockOnce, sich als Anmeldeobjekt einzurichten. macOS kann dafür eine Bestätigung verlangen. Das Beenden der App lässt bestehende Verbindungen bestehen.
- Verwende die Automatik nur in vertrauenswürdigen Netzwerken. Ein Bonjour-Name und das Gerätesymbol belegen die Identität des Servers nicht. Pausiere bei Bedarf alle automatischen Verbindungen.
- Passwörter werden im lokalen macOS-Schlüsselbund gespeichert. Die Konfigurationsdatei im App-Container enthält Server, Freigaben und Kontoreferenzen. Die App hat keine eigene Telemetrie.
- Auch bei geschlossenem Fenster prüft DockOnce aktive Freigaben ungefähr alle zwei Minuten über Metadaten des eingebundenen Volumes und eine kurze TCP-Verbindung pro Server. Bei unklarem Status verkürzt sich das Intervall auf etwa 20 Sekunden. Ein Timeout allein führt nie zum Auswerfen. Meldet macOS wiederholt eine veraltete oder getrennte Sitzung und ist der Server erreichbar, versucht DockOnce bei aktivierter Wiederverbindung nach mindestens 90 Sekunden ein reguläres Auswerfen. Wenn macOS das ablehnt, bleibt das Volume eingebunden.
- Bei einem Netzverlust wartet DockOnce auf die Netzrückkehr. Weitere Versuche erfolgen mit wachsenden Abständen bis etwa fünf Minuten. Bei abgewiesenen Anmeldungen stoppt die App weitere automatische Versuche für das Konto. Sie erzwingt kein Auswerfen belegter Laufwerke.
- **Einstellungen → Updates** bietet eine manuelle Suche und optionale automatische Installation. Die automatische Suche ist im offiziellen Build voreingestellt. Dabei ruft Sparkle den signierten Update-Feed über GitHub ab.

## Entwicklung

Für den Build werden Xcode mit dem macOS-27-SDK und Swift 6 sowie ein eigenes Signierungsteam benötigt. Passe Team und Bundle-ID für eigene Builds an. Für Version 1.0.11 lade das [SMB-Paket](https://github.com/a-volz/DockOnce/releases/download/v1.0.11/DockOnce-SMB-1.0.11.tar.gz) herunter und entpacke es direkt unter `Vendor/MacSMB` (ohne zusätzlichen Unterordner). Das Buildskript prüft dessen Dateien gegen `Scripts/MacSMB.sha256`. Es lädt Sparkle 2.10.0 bei Bedarf und prüft die SHA-256-Prüfsumme.

```sh
swift test
Scripts/local.sh -allowProvisioningUpdates
Scripts/test.sh
```

Der lokale Build liegt in `Build/DockOnce.app`. Lokale Builds haben keinen öffentlichen Updatekanal. Die Auswahl nutzt eine angepasste dynamische libsmb2-Bibliothek mit MIT Kerberos 1.22.2 und Apple-Local-KDC-Unterstützung. Bei passenden Servern verwendet sie IAKERB für lokale Mac-Konten. Nach einer abgelehnten Anmeldung erfolgt kein automatischer Wechsel zu NTLM. Das SMB-Paket enthält die Bibliotheksquellen, Änderungen, Lizenzhinweise und die universelle macOS-Kerberos-Bibliothek. Zum Neubauen von Kerberos im Paketstamm `python3 Tools/build-kerberos.py` ausführen. Das Einbinden übernimmt macOS über NetFS. Wenn ein Server keine Liste liefert, kann eine vollständige SMB-Adresse eingegeben werden.

[Release-Ablauf](Releases/README.md) · [Lizenzhinweise zu Sparkle](Resources/Sparkle-LICENSE.txt) · [libsmb2 (LGPL 2.1 oder neuer)](Resources/libsmb2-LICENSE.txt)
