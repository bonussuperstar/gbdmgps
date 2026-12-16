# GbCgbV9Dev — Emulador Game Boy / Game Boy Color i Suite de Desenvolupament

Emulador de **Nintendo Game Boy (DMG)** i **Game Boy Color (CGB)** escrit íntegrament en **PowerShell** i **C#**, dissenyat amb una arquitectura híbrida d'alt rendiment, inspecció de maquinari en temps real i sortida de telemetria d'àudio mitjançant *Named Pipes* per a visualitzadors externs accelerats per maquinari.

---

## 1. Arquitectura Híbrida: Nucli en C# i Interfície en PowerShell

El projecte divideix la càrrega de treball segons la naturalesa de cada tasca, combinant la velocitat de codi compilat amb la flexibilitat d'un entorn de *scripting* modular sense dependències externes ni instal·ladors:

| Capa | Ubicació | Llenguatge | Responsabilitat principal |
| :--- | :--- | :--- | :--- |
| **Nucli d'emulació** | `core\*.cs` | C# (.NET) | Execució cicle a cicle de la CPU SM83, PPU (DMG/CGB), APU de 4 canals, controladors MBC, renderitzat en memòria i servidor de *Named Pipe*. |
| **Mòduls d'interfície i Dev** | `ui\*.ps1` | PowerShell (WinForms) | Finestra principal, gestió de ROMs i desats, inspectors de VRAM/OAM, desensamblador de CPU, oscil·loscopi d'àudio i llançador de plugins. |
| **Punt d'entrada** | `GameBoyCGB_Dev.ps1` | PowerShell | Compila al vol els fitxers `core\*.cs` en memòria amb `Add-Type`, carrega seqüencialment els mòduls `ui\*.ps1` i arrenca el bucle principal. |
| **Visualitzadors externs** | `visualizers\*.ps1` | PowerShell + Direct3D 9 | Processos independents que llegeixen la telemetria musical del *pipe* i renderitzen efectes gràfics a 60 FPS sense afectar l'emulació. |

### Per què executar el nucli en C# dins de PowerShell?

* **Rendiment sostingut a 60 FPS:** L'emulació d'una Game Boy Color a doble velocitat (8,38 MHz) exigeix milions d'operacions per segon entre decodificació d'instruccions, gestió d'interrupcions, mescla d'àudio a 44,1 kHz i composició de píxels per línia d'escombrat (*scanline*). En compilar `core\*.cs` mitjançant `Add-Type`, tot aquest bucle crític s'executa com a codi natiu IL gestionat per la CLR de .NET.
* **Accés directe a memòria i GDI+/Win32:** El llenç gràfic (`GbCanvas`) i el bucle d'execució (`EmulatorRunner`) transfereixen el *framebuffer* de 160×144 píxels mitjançant punters i matrius d'enters sense sobrecàrrega d'objectes de PowerShell.
* **Iteració ràpida a la capa visual:** Tota la interfície d'usuari i les eines de depuració (`ui\01-Config.ps1` fins a `ui\10-MainForm.ps1`) es mantenen en scripts llegibles i modulars, permetent modificar menús, dreceres o inspectors sense recompilar cap llibreria externa.

---

## 2. Sistema de Telemetria Musical per *Named Pipes* (Protocol `GBMV`)

Per separar el renderitzat visual intensiu del fil d'emulació i permetre que qualsevol desenvolupador creï visualitzadors propis, l'APU exposa l'estat intern dels seus 4 canals d'àudio a través d'un *Named Pipe* local de Windows (`\\.\pipe\GbCgbV9Dev_MusicVis`).

### Flux de comunicació entre processos

1. **Captura a l'APU (`core\`):** A cada fotograma (~60 Hz), el sintetitzador recull l'estat instantani dels quatre canals del xip de so (Pols 1 amb *sweep*, Pols 2, Ona programable i Soroll LFSR).
2. **Empaquetat binari (`ApuMusicPipe.cs`):** El servidor serialitza les mètriques en una trama compacta de **128 bytes** amb capçalera màgica `GBMV` (versió 1) i l'envia de manera asíncrona i no bloquejant. Si no hi ha cap client connectat, l'emulador descarta l'enviament sense consumir CPU.
3. **Consum extern (`visualizers\*.ps1`):** Quan s'obre un visualitzador des de **Dev → Visualitzadors musicals** (o s'executa manualment en una segona consola), el client es connecta al *pipe*, llegeix els paquets de 128 bytes i alimenta un motor gràfic propi accelerat per **Direct3D 9** (com els modes *Mandala* o *Túnel 3D*).

### Dades incloses a cada trama `GBMV` (128 bytes)

* **Identificació i sincronia:** Signatura `GBMV`, versió de protocol, comptador de fotograma i estat global dels registres mestres (`NR50`, `NR51`, `NR52`).
* **Canal 1 i Canal 2 (Ona quadrada):** Freqüència en Hz, període brut d'11 bits, volum actual de l'envolupant (0–15), cicle de treball (*duty cycle* 12,5%, 25%, 50%, 75%) i estat d'activació (*trigger*).
* **Canal 3 (Ona personalitzada):** Freqüència en Hz, nivell de sortida, estat d'activació i còpia dels 16 bytes (32 mostres de 4 bits) de la taula d'ona (`Wave RAM`).
* **Canal 4 (Soroll):** Freqüència estimada del divisor, amplada del registre LFSR (7 o 15 bits), volum d'envolupant i estat d'activació.

---

## 3. Lectura Nativa de ROMs Comprimides en `.zip`

El gestor de càrrega (`ui\02-RomAndSaves.ps1`) admet fitxers `.gb`, `.gbc`, `.sgb` i arxius comprimits `.zip` tant des del diàleg **Arxiu → Obrir ROM (.gb/.gbc/.zip)...** com mitjançant arrossegament directe (*Drag & Drop*) sobre la finestra de l'emulador.

### Descompressió en memòria i persistència externa

* **Extracció sense fitxers temporals:** Quan s'obre un `.zip`, la funció `Get-RomBytes` utilitza `System.IO.Compression.ZipFile` per inspeccionar les entrades de l'arxiu, localitza la primera ROM vàlida (`.gb`, `.gbc` o `.sgb`) amb mida superior a zero i la bolca directament a un `System.IO.MemoryStream` per lliurar l'array de bytes al nucli C#. No s'escriu cap fitxer temporal al disc ni es modifica el `.zip` original.
* **Fitxers auxiliars al costat del `.zip`:** L'emulador conserva la ruta original del fitxer `.zip` com a referència del cartutx carregat. D'aquesta manera, tots els fitxers associats es llegeixen i es desen de manera externa al mateix directori que el `.zip` i amb el mateix nom base:
  * **Partides desades i rellotge en temps real:** `Joc.sav` (incloent-hi els 48 bytes d'estat RTC en cartutxos MBC3).
  * **Taules de símbols de depuració:** `Joc.sym` per al desensamblador de CPU.
  * **Trucs i pegats en memòria:** `Joc.cht`.
  * **Historial d'accés ràpid:** La llista de *ROMs recents* registra directament la ruta del `.zip`.

---

## 4. Estructura del Repositori

```text
GbCgbV9Dev/
├── GameBoyCGB_Dev.ps1          # Punt d'entrada principal
├── core/                       # Nucli d'emulació en C# (CPU, PPU, APU, MBC, Pipe)
├── ui/                         # Mòduls WinForms i inspectors de depuració
└── visualizers/                # Visualitzadors musicals externs (Direct3D 9)
```

### Posada en marxa

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\GameBoyCGB_Dev.ps1
```

També es pot passar directament la ruta d'una ROM o d'un fitxer `.zip` com a argument d'inici:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\GameBoyCGB_Dev.ps1 -RomPath ".\roms\Joc.zip"
```

---

*Documentació generada amb el suport de Gemini.*