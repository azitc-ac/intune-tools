# Rückkehrpunkte

Freigegebene Stände, zu denen man zurückkehren kann, wenn ein neuerer Stand
etwas bricht.

---

## IntuneWin32Helper 2.0.0

| | |
|---|---|
| Commit | `dd47702` |
| Tag | `IntuneWin32Helper-v2.0.0` |
| Vom Tool selbst gemeldet | `$toolVersion = "2.0"` in `start-IntuneWin32Helper.ps1` |

Zurückkehren:

```powershell
git fetch origin --tags
git checkout IntuneWin32Helper-v2.0.0
```

Der **Tag** ist der verbindliche Rückweg: Er ist unveränderlich und zeigt auf
`dd47702`. In diesem Stand gibt es noch **keine** `VERSION`-Datei; die Zahl 2.0.0
folgt dem, was das Tool selbst meldet.

### Was dieser Stand kann

- Der Tenant-Dialog erscheint genau **einmal pro Lauf**, nicht pro App.
- `Update-DeployScript` zieht bestehende `deploy.ps1` aus der aktuellen Vorlage
  nach und sichert die alte als `deploy.ps1.bak`.
- Paketbau und Upload nach Intune.

### Bekannte Einschränkungen dieses Stands

Wer hierher zurückkehrt, holt sich diese Einschränkungen mit zurück; der aktuelle
Stand auf `main` hat sie nicht mehr:

- **Ein fehlgeschlagener Upload meldet trotzdem „Finished."** Scheitert der
  Upload (etwa mit Azure 403 „SAS identifier cannot be found"), läuft das Skript
  weiter und die App bleibt ohne Inhalt in Intune liegen. In einem größeren
  Stapel fällt das nicht auf.
- **Die WinGet-Erkennung ist versionsblind.** `winget list --id X` meldet die
  App, sobald die ID vorhanden ist. Eine veraltete Fassung gilt als aktuell und
  wird nie erneuert.
- **Logo-URLs ohne `.png`-Endung gehen in einen Upload zu Cloudinary.** Mit
  leeren Zugangsdaten – wie in der Beispielkonfiguration – bricht der Paketbau
  dabei ab.
- Jede App bekommt dieselbe Requirement Rule (x64 / W10_20H2).
- Erkennung immer per Skript, auch bei MSI mit vorliegendem ProductCode.
- Kein Inventar: nicht erkennbar, welche Definition kein Paket hat, welches
  Paket nicht veröffentlicht ist oder wo eine App doppelt in Intune liegt.

---

## Bekannte Grenzen des aktuellen Stands

- **Upload:** Gelegentlich scheitert der erste Block eines Uploads mit Azure 403
  „AuthenticationFailed". IntuneWin32App ab 1.5.0 wiederholt ihn selbst und der
  Upload geht durch; das Modul deshalb nicht durch 1.4.4 ersetzen.
- **Apps ohne Vermerk gelten als fremd**, auch wenn eine ältere Version des Tools
  sie angelegt hat. Sie sind nur über „Foreign apps in Intune" zu sehen und von
  hier nicht zu löschen. Gehört eine solche App dazu, hilft eine Definition in
  `Apps.csv`.
- **Installer einer Nicht-WinGet-App:** *Build package* wartet in der **Konsole**
  auf ENTER, damit der Installer nach `Files\` gelegt werden kann; in der
  Oberfläche gibt es dafür keinen eigenen Schritt.
- Die Ansichtsauswahl im Hauptfenster wird nicht gespeichert; das Fenster startet
  immer mit ausgeblendeten fremden Apps.
- Aus einer Zeile, die nur in Intune liegt, lässt sich keine Definition erzeugen.
- Supersedence wird nicht unterstützt.
