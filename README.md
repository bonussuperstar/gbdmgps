# Game Boy DMG Emulator in PowerShell (v8-Dev)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero%20(Standalone)-2EA44F)
![Architecture](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Emulador complet i entorn avançat de desenvolupament i depuració de **Nintendo Game Boy (DMG-01)** contingut en **un únic script autònom de PowerShell (`GameBoyDMG_Dev.ps1`)**, sense dependències externes, sense DLL de tercers i compatible tant amb **Windows PowerShell 5.1** com amb **PowerShell 7+** (i compilable a `.exe` amb `ps2exe`).

> **Nota d'autoria:** El codi d'aquest projecte i tota la seva documentació tècnica han estat creats per **Gemini**.

---

## Característiques principals

### Emulació i ús diari
* **Fitxer únic i zero dependències:** tot el maquinari emulat (CPU, PPU, APU, XInput, sortida d'àudio nativa, les 7 eines de depuració i la interfície WinForms) viu dins d'un sol `.ps1`.
* **CPU Sharp SM83 completa:** suport per als 256 *opcodes* base i els 256 amb prefix `0xCB`, gestió exacta de *flags* (`DAA`, `ADD SP, r8`), `HALT`, retard d'`EI` i les 5 interrupcions de maquinari (incloent Serial).
* **PPU per *scanline* (160×144):** capes *Background*, *Window* (amb comptador intern `winLine`) i fins a 40 *Sprites* (8×8 i 8×16, límit de 10 per línia, prioritat DMG), DMA (`0xFF46`) i interrupcions `STAT`/`LYC`.
* **APU de 4 canals en temps real:** *Pulse+Sweep*, *Pulse*, *Wave RAM* i *Noise (LFSR)* amb sortida PCM estèreo a 44.100 Hz / 16 bits via `winmm.dll` (`CALLBACK_NULL`), Control Dinàmic de Freqüència (DRC), filtre passa-alts i diagnòstic integrat.
* **Controladors de cartutx (MBC):** compatibilitat amb **ROM-Only**, **MBC1**, **MBC2** (512 × 4 bits), **MBC3** (sense RTC) i **MBC5**.
* **Desat de partides, recents i configuració persistent:**
  * Auto-desat en calent de memòria de bateria (`.sav`) ~1,5 s després de cada escriptura del joc.
  * **Save States de 5 ranures (`.st1`–`.st5`):** format `GBST v2` (retrocompatible amb `v1`), amb validació de *hash* FNV-1a.
  * **Configuració JSON (`GameBoyDMG_config.json`):** desa i restaura automàticament la paleta, el volum, el silenci, les opcions de vídeo, la disposició del comandament i les **4 últimes ROMs carregades** (`Arxiu → ROMs recents`).
* **Comandament XInput + Teclat simultanis:** autodetecció (`xinput1_4.dll` → `1_3` → `9_1_0`) i mode de botons intercanviable (**Xbox** o **estil Nintendo**).
* **Vídeo estable sense tremolors ni *tearing*:** doble *buffer* sincronitzat a VBlank (`LY == 144`), VSync via `DwmFlush`, escalat enter exacte, *LCD Ghosting* i suport High-DPI.

### Suite per a desenvolupadors (`v8-Dev` · Fases 1, 2 i 3)
Accessible des del menú **Dev** mitjançant finestres flotants independents (no modals) refrescades a ~20 Hz sense penalitzar els 60 FPS del nucli:

* **Visor de VRAM i Tilemaps (`Ctrl+1`):** 384 *tiles* (`0x8000`–`0x97FF`) a 2×, mapa complet 256×256 (`0x9800`/`0x9C00`) amb rectangle vermell *wrap-around* del *viewport* (`SCX`/`SCY`), inspecció d'adreces amb el ratolí, registres PPU en viu i commutadors de capes (**Background**, **Window**, **Sprites**).
* **Consola del Port Sèrie (`Ctrl+2`):** captura transferències de `0xFF01` (`SB`) / `0xFF02` (`SC`) en mode **ASCII** o **HEX** per passar tests de Blargg (`cpu_instrs.gb`) o depurar *homebrew*.
* **Oscil·loscopi APU (`Ctrl+3`):** visualització en temps real dels 4 canals (`CH1`–`CH4`) amb *trigger* d'estabilització, freqüència en Hz, volum, *duty* i gràfica de barres de les 32 mostres de 4 bits de la **Wave RAM (`0xFF30`–`0xFF3F`)**.
* **Depurador de CPU Sharp SM83 (`Ctrl+4`):** finestra redimensionable (`780×680`), desassemblador en directe (36 línies, marcadors `>` PC, `*` Breakpoint i etiquetes `.sym`), registres/flags/bancs/cicles, vista de pila (`SP`), execució **Step Into (`F11`)**, **Step Over (`F8`)**, **Step Scanline**, **Step Frame (`F7`)**, **Breakpoints (`PC`)**, **Watchpoints d'escriptura (`Write`)** en O(1) i botó directe de **Trace Logger**.
* **Visor i Editor Hexadecimal (`Ctrl+5`):** inspecció dels 64 KB complets amb salts ràpids (`ROM0`, `ROMN`, `VRAM`, `ERAM`, `WRAM`, `OAM`, `I/O`, `HRAM`), resolució d'adreces per nom `.sym`, edició en calent (**Poke**) i creació directa de *Watchpoints*.
* **Inspector d'OAM (`Ctrl+6`):** graella visual nativa (`OamCanvas`, 8×5 sprites escalats a 4× sobre fons de transparència), taula en viu dels 40 sprites (`X`, `Y`, `Tile`, `OBP0`/`OBP1`, *flips*, prioritat) i salt directe a `$FE00` a l'Editor Hexadecimal.
* **Cercador de RAM i Cheats (`Ctrl+7`):** cerca iterativa en `WRAM` + `HRAM` (+ `ERAM` opcional) per valor exacte, desconegut, canviat, sense canvis, augmentat o disminuït; congelació en temps real per fotograma (*Freeze*) i desat/càrrega de fitxers `.cht`.
* **Símbols `.sym` (RGBDS / GBDK / BGB) i Trace Logger:** càrrega automàtica de `<NomROM>.sym` en obrir la ROM (i manual des del menú **Dev**), resolució de noms a totes les caixes d'adreça i registre d'execució de CPU a fitxer `.trace` amb *buffer* de 64 KB.

---

## Arquitectura del nucli (`GbDmgV8Dev`)

| Component | Funció i implementació |
| :--- | :--- |
| **`Emulator`** | CPU Sharp SM83, bus de 64 KB, MBC0/1/2/3/5, timers, port sèrie, joypad combinat, PPU per *scanline* amb capes commutables, Save States (`v1`/`v2`), desassemblador + `.sym`, *breakpoints*/*watchpoints* O(1), `Peek`/`Poke`, OAM, Cercador RAM/Cheats i Trace Logger. |
| **`Apu`** | Síntesi dels 4 canals (`0xFF10`–`0xFF3F`), *Frame Sequencer* a 512 Hz, *boxcar downsampling* (4,19 MHz → 44,1 kHz), filtre passa-alts i 4 *ring buffers* sense bloqueig per a l'oscil·loscopi. |
| **`WaveOutPlayer`** | Sortida PCM nativa via P/Invoke a `winmm.dll` (`CALLBACK_NULL`) amb 6 buffers circulars *pinned*, to de prova de 440 Hz i diagnòstic d'errors. |
| **`XInputReader`** | Lector natiu de comandaments amb detecció automàtica de DLL, D-Pad, stick analògic, turbo (`RT`/`RB`) i re-escaneig de baix consum. |
| **`GbCanvas` + Canvases Dev** | Controls WinForms amb memòria *pinned* (`GbCanvas`, `VramTilesCanvas`, `TilemapCanvas`, `OamCanvas`) i `ApuScopeCanvas` per a dibuix GDI+ sense parpelleig ni `LockBits`. |
| **`EmulatorRunner`** | Fil dedicat (`AboveNormal`) sincronitzat a **59,7275 FPS** amb `Stopwatch`, `timeBeginPeriod(1)`, `DwmFlush` (VSync), Control Dinàmic de Freqüència (±1,5%) i aturada immediata en saltar un *breakpoint*/*watchpoint*. |

---

## Documentació tècnica

* **Guia tècnica pas a pas:** [`docs/GUIA_TECNICA.md`](docs/GUIA_TECNICA.md)
* **Postmortem d'evolució (`v1` → `v8-Dev`):** [`docs/POSTMORTEM.md`](docs/POSTMORTEM.md)
* **Visor web (GitHub Pages):** carpeta [`docs/`](docs/index.html) amb botons de navegació directa (**Guia** / **Postmortem**), índex lateral filtrable, mode fosc/clar, ressaltat de codi i diagrames Mermaid.

---

## Requisits i ús

* **Sistema operatiu:** Windows 10 o Windows 11.
* **Intèrpret:** Windows PowerShell 5.1 o PowerShell 7+.
* **ROMs:** fitxers `.gb` obtinguts legalment (no inclosos al repositori; protegits al `.gitignore`).

```powershell
# Clonar el repositori
git clone https://github.com/kamencesc/GameBoyDMG-PowerShell.git
cd GameBoyDMG-PowerShell

# Obrir buit i arrossegar-hi una ROM .gb (o Arxiu -> Obrir ROM / ROMs recents)
.\GameBoyDMG_Dev.ps1

# O carregar una ROM directament
.\GameBoyDMG_Dev.ps1 -RomPath "C:\ROMs\Tetris.gb"
```

> Si Windows bloqueja l'execució de scripts locals per política de seguretat:
> ```powershell
> powershell -ExecutionPolicy Bypass -File .\GameBoyDMG_Dev.ps1
> ```

---

## Controls i dreceres

### Joc (Teclat i Comandament XInput)

| Game Boy | Teclat | Comandament XInput (Xbox / compatible) |
| :--- | :--- | :--- |
| **Creueta (D-Pad)** | Fletxes (`↑ ↓ ← →`) o `W A S D` | D-Pad o Stick analògic esquerre |
| **Botó A** | `Z` o `J` | `A` o `Y` *(invertible a estil Nintendo)* |
| **Botó B** | `X` o `K` | `B` o `X` *(invertible a estil Nintendo)* |
| **Start** | `Enter` | `Start` (`Menu`) |
| **Select** | `Shift` o `Backspace` | `Back` (`View`) |
| **Turbo (`×3`)** | Mantenir `Espai` | Mantenir gatell dret (`RT`) o `RB` |

### Emulador, Vídeo, Àudio i Save States

| Tecla | Funció |
| :--- | :--- |
| `Ctrl + O` | Obrir ROM (`.gb`) |
| `P` / `R` | Pausa / Reiniciar consola |
| `F9` / `F10` | **Desar / Carregar Save State** a la ranura activa |
| `1` – `5` | Seleccionar ranura de Save State (`S1` – `S5`) |
| `F1` – `F4` | Canviar paleta (desada automàticament al JSON) |
| `F5` / `F6` / `F7` / `F8` | Commutar *LCD Ghosting* / Escalat enter / VSync / Filtre bilineal |
| `M` / `+` / `-` | Silenciar / Pujar volum / Baixar volum (desat al JSON) |

### Eines per a desenvolupadors (`v8-Dev`)

| Tecla / Menú | Funció |
| :--- | :--- |
| `Ctrl + 1` | Obrir **Visor VRAM i Tilemaps** + Capes PPU |
| `Ctrl + 2` | Obrir **Consola del Port Sèrie (`0xFF01`/`0xFF02`)** |
| `Ctrl + 3` | Obrir **Oscil·loscopi APU (4 Canals + Wave RAM)** |
| `Ctrl + 4` | Obrir **Depurador CPU SM83** *(dins la finestra: `F5` Run/Pausa, `F11` Step Into, `F8` Step Over, `F7` Step Frame)* |
| `Ctrl + 5` | Obrir **Visor i Editor Hexadecimal (64 KB + Poke + Watchpoints)** |
| `Ctrl + 6` | Obrir **Inspector OAM (40 Sprites 4× + taula en directe)** |
| `Ctrl + 7` | Obrir **Cercador de RAM i Cheats (congelació + `.cht`)** |
| `Dev → Carregar símbols (.sym)` | Carregar manualment un fitxer de símbols RGBDS/GBDK |
| `Dev → Trace Logger CPU` | Enregistrar l'execució de CPU en un fitxer `.trace` |

---

## Limitacions conegudes

* **Només Game Boy clàssica (DMG):** no implementa doble velocitat ni paletes RGB de Game Boy Color (les ROMs híbrides retrocompatibles funcionen en mode DMG).
* **PPU per *scanline*:** no emula canvis de registres a meitat de línia (*mid-scanline effects*).
* **Sense RTC ni Cable Link extern:** els registres RTC d'MBC3 retornen un *stub* fix; el port sèrie emula transferències amb rellotge intern cap a la consola de depuració (`0xFF` d'entrada).

---

## Autoria i avís legal

* **Codi i documentació creats per Gemini** (IA).
* Projecte amb finalitat exclusivament educativa i tècnica. No inclou ni distribueix ROMs ni la *Boot ROM* original de Nintendo. "Game Boy" és una marca registrada de Nintendo Co., Ltd.