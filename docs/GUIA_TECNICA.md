# Guia Tècnica Pas a Pas: Emulador de Game Boy DMG i Game Boy Color en PowerShell (`v9-CGB`)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Hardware](https://img.shields.io/badge/Hardware-DMG--01%20%7C%20CGB-88C070)
![Core](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Aquest manual desglossa l'arquitectura modular i el codi font de `GameBoyCGB_Dev.ps1` (`GbCgbV9Dev`) perquè puguis entendre, depurar i ampliar un emulador complet de **Game Boy (DMG-01)** i **Game Boy Color (CGB)** amb 7 eines de desenvolupament i zero dependències externes.

> **Nota d'autoria:** El codi d'aquest projecte i aquesta guia tècnica han estat creats per **Gemini**.

---

## Índex

1. [Arquitectura híbrida i modular (`core/` + `ui/` + `Build-SingleFile`)](#1-arquitectura-híbrida-i-modular-core--ui--build-singlefile)
2. [El cor del sistema: fils i sincronització (`EmulatorRunner`)](#2-el-cor-del-sistema-fils-i-sincronització-emulatorrunner)
3. [El bus de memòria, bancs CGB (`VBK`/`SVBK`), MBC i RTC](#3-el-bus-de-memòria-bancs-cgb-vbksvbk-mbc-i-rtc)
4. [La CPU Sharp SM83 i el mode de doble velocitat (`KEY1`)](#4-la-cpu-sharp-sm83-i-el-mode-de-doble-velocitat-key1)
5. [Timers, port sèrie i entrada combinada (Teclat + XInput)](#5-timers-port-sèrie-i-entrada-combinada-teclat--xinput)
6. [La PPU DMG/CGB, CRAM RGB555 i GDMA/HDMA](#6-la-ppu-dmgcgb-cram-rgb555-i-gdmahdma)
7. [L'APU, `waveOut` i el Control Dinàmic de Freqüència](#7-lapu-waveout-i-el-control-dinàmic-de-freqüència)
8. [Save States (`GBST v3`), `.sav` amb RTC de 48 bytes i JSON](#8-save-states-gbst-v3-sav-amb-rtc-de-48-bytes-i-json)
9. [Eines per a desenvolupadors adaptades a Game Boy Color](#9-eines-per-a-desenvolupadors-adaptades-a-game-boy-color)
10. [La capa WinForms en PowerShell i flux de compilació](#10-la-capa-winforms-en-powershell-i-flux-de-compilació)
11. [Possibles ampliacions futures](#11-possibles-ampliacions-futures)

---

## 1. Arquitectura híbrida i modular (`core/` + `ui/` + `Build-SingleFile`)

La CPU Sharp SM83 corre a **4,194304 MHz** en mode DMG i a **8,388608 MHz** en mode de doble velocitat CGB (~70.224 cicles base per fotograma). Per mantenir velocitat nativa sense dependències externes:

* **Nucli C# dividit en `core/*.cs`:** `GameBoyCGB_Dev.ps1` compila tots els fitxers `.cs` en un únic ensamblat JIT mitjançant `Add-Type -Path`. La classe principal fa servir `public partial class Emulator` repartida en 6 fitxers (`Core`, `Cgb`, `Cpu`, `Ppu`, `SaveState`, `Debug`), facilitant l'edició amb IntelliSense i sense superar unes poques centenes de línies per fitxer.
* **Capa WinForms modular a `ui/*.ps1`:** el carregador executa `01-Config.ps1` fins a `10-MainForm.ps1` en ordre alfabètic mitjançant *dot-sourcing* (`. $file.FullName`), compartint totes les variables `$script:*` i funcions en un únic àmbit.
* **Empaquetador `Build-SingleFile.ps1`:** quan cal distribuir un únic `.ps1` autònom o compilar a `.exe` amb `ps2exe`, fusiona tots els `core/*.cs` (deduplicant automàticament els `using`) i concatena `ui/*.ps1` dins de `dist/GameBoyCGB_Dev_Standalone.ps1`.

```mermaid
flowchart LR
    subgraph LOADER["GameBoyCGB_Dev.ps1 (Carregador)"]
        INIT[Add-Type -Path core/*.cs<br/>Dot-sourcing ui/*.ps1]
    end

    subgraph PS["ui/ · Capa PowerShell (Fil UI / WinForms)"]
        UI[10-MainForm · Menús DMG/CGB i Recents]
        CFG[01-Config / 02-RomAndSaves · JSON, .sav+RTC, .st*]
        DEV[03..09 · 7 Finestres Dev: VRAM+CRAM, Sèrie, Scope, CPU, Hex, OAM, Cheats]
        DEVT[devTimer 50 ms / uiTimer 500 ms]
    end

    subgraph CS["core/ · Nucli C# compilat (GbCgbV9Dev)"]
        RUN[EmulatorRunner - Fil dedicat]
        PAD[XInputReader]
        EMU[Emulator partial: Core + Cgb + Cpu + Ppu + SaveState + Debug]
        APU[Apu: 4 Canals + Ring Buffers Scope]
        WAV[WaveOutPlayer - winmm.dll]
        CAN[GbCanvas + VRAM/Tilemap/CgbPalette/OAM/Scope Canvases]
    end

    INIT --> PS
    INIT --> CS
    UI -->|SetKey / Pause / Opcions CGB| EMU
    PAD -->|Poll| RUN
    RUN -->|RunFrame| EMU
    EMU -->|Step baseCycles| APU
    APU -->|PushSample| WAV
    RUN -->|BeginInvoke| CAN
    DEVT -->|Snapshots 20 Hz| EMU
    DEVT -->|Scope 20 Hz| APU
    DEV -->|Step / BP / WP / Poke / Cheats 8B| EMU
    CFG -->|LoadRom / SaveState v3 / .sym| EMU
```

---

## 2. El cor del sistema: fils i sincronització (`EmulatorRunner`)

Executar l'emulador amb `System.Windows.Forms.Timer` causa *judder* per la granularitat de ~15,6 ms de `WM_TIMER`. `EmulatorRunner` resol l'estabilitat de vídeo i temps amb sis mecanismes:

1. **Fil dedicat (`ThreadPriority.AboveNormal`):** desacobla l'emulació del fil UI.
2. **Rellotge d'alta resolució:** `timeBeginPeriod(1)` (`winmm.dll`) + `System.Diagnostics.Stopwatch`.
3. **VSync via `DwmFlush()`:** sincronitza amb el compositor d'escriptori de Windows preservant els **59,7275 FPS** exactes en monitors de 60, 120 o 144 Hz.
4. **Repintat sense col·lapse (`Interlocked.Exchange`):** evita acumular crides `BeginInvoke` pendents quan l'usuari arrossega finestres.
5. **Aturada immediata per depuració:** després de cada `RunFrame`, si `emu.BreakTriggered` és cert, el bucle pausa automàticament i el `devTimer` porta al davant el Depurador de CPU.
6. **Cadenats separats:** `emuLock` (estat CPU/memòria/PPU/CGB/depuració), `frameLock` (`frontBuffer`), `keyLock` (teclat + XInput) i `serialLock` (port sèrie).

---

## 3. El bus de memòria, bancs CGB (`VBK`/`SVBK`), MBC i RTC

La Sharp SM83 adreça un espai de **64 KB (`0x0000`–`0xFFFF`)**, ampliat en mode CGB mitjançant commutació de bancs interns a `Emulator.Core.cs` i `Emulator.Cgb.cs`:

| Rang | Mida DMG | Mida CGB | Component i registre de banc |
| :--- | :--- | :--- | :--- |
| `0x0000` – `0x3FFF` | 16 KB | 16 KB | **ROM Banc 0** (capçalera `0x0143` identifica CGB: `0x80` híbrid, `0xC0` exclusiu). |
| `0x4000` – `0x7FFF` | 16 KB | 16 KB | **ROM Banc N** (controlat per MBC1/2/3/5). |
| `0x8000` – `0x9FFF` | 8 KB | **16 KB (2 bancs)** | **VRAM** — seleccionat per **`VBK` (`0xFF4F`)** bit 0. Banc 0: tiles + índexs; Banc 1: tiles extres + atributs de color. |
| `0xA000` – `0xBFFF` | 8 KB | 8 KB | **ERAM / MBC3 RTC** — RAM del cartutx o registres RTC `0x08`–`0x0C`. |
| `0xC000` – `0xCFFF` | 4 KB | 4 KB | **WRAM Banc 0** (sempre fix). |
| `0xD000` – `0xDFFF` | 4 KB | **28 KB (Bancs 1–7)** | **WRAM Commutable** — seleccionat per **`SVBK` (`0xFF70`)** bits 0–2 (`0` mapeja al banc `1`). |
| `0xE000` – `0xFDFF` | ~7,5 KB | ~7,5 KB | **Echo RAM** — mirall exacte de `WRAM0` (`0xE000–0xEFFF`) i del banc actiu `WRAMX` (`0xF000–0xFDFF`). |
| `0xFE00` – `0xFE9F` | 160 B | 160 B | **OAM** (40 sprites × 4 bytes). |
| `0xFF00` – `0xFF7F` | 128 B | 128 B | **Registres I/O** (DMG + CGB: `KEY1`, `VBK`, `HDMA1–5`, `BCPS/BCPD`, `OCPS/OCPD`, `SVBK`). |
| `0xFF80` – `0xFFFE` | 127 B | 127 B | **HRAM** (accessible durant DMA). |
| `0xFFFF` | 1 B | 1 B | **IE** (*Interrupt Enable*). |

### MBC3 Real-Time Clock (RTC)

Els cartutxos `0x0F` i `0x10` (*Pokémon Or, Plata, Cristall*) mapegen 5 registres de rellotge (`0x08` segons, `0x09` minuts, `0x0A` hores, `0x0B` dies baix, `0x0C` dies alt + bit `Halt` + `Carry`) quan `ramBank` està entre `0x08` i `0x0C`.
* Escriure la seqüència **`0x00` → `0x01`** a `0x6000`–`0x7FFF` congela una instantània consistent (`LatchRtc()`) després de calcular el temps transcorregut des de `rtcBaseUnixSec`.
* Escriure a qualsevol registre RTC marca `ramDirty = true` perquè l'auto-desat en calent actualitzi el `.sav` al disc.

---

## 4. La CPU Sharp SM83 i el mode de doble velocitat (`KEY1`)

En arrencar (`ResetInternal`), el valor del registre **`A`** indica al programari el tipus de consola:
* **DMG:** `A = 0x01`, `F = 0xB0`, `BC = 0x0013`, `DE = 0x00D8`, `HL = 0x014D`.
* **CGB:** `A = 0x11`, `F = 0x80`, `BC = 0x0000`, `DE = 0xFF56`, `HL = 0x000D`.

### Commutació 4,19 MHz ↔ 8,38 MHz (`KEY1` + `STOP`)

Quan un joc CGB escriu el bit 0 de **`KEY1` (`0xFF4D`)** i executa **`STOP` (`0x10`)**, `PerformSpeedSwitchIfArmed()` commuta `doubleSpeed`, desarma el bit 0 i reseteja `divCounter`.

A diferència de la CPU i els Timers (`DIV`/`TIMA`), la **PPU, l'APU i el port sèrie continuen treballant a 4,19 MHz**. `StepSubsystems()` centralitza aquesta divisió tant a `RunFrame()` com a tots els *steps* del depurador:

```csharp
private int StepSubsystems(int cpuCycles, bool dropAudioIfFull)
{
    totalCycles += cpuCycles;
    UpdateTimers(cpuCycles); // 2x en doble velocitat

    int baseCycles = doubleSpeed ? (cpuCycles >> 1) : cpuCycles;
    UpdateSerial(baseCycles);
    UpdatePpu(baseCycles);   // Sempre 70.224 cicles base per fotograma
    Audio.Step(baseCycles, dropAudioIfFull);
    return baseCycles;
}
```

---

## 5. Timers, port sèrie i entrada combinada (Teclat + XInput)

* **Timers:** `DIV` (`0xFF04`) és el byte alt de `divCounter`; `TIMA` (`0xFF05`) incrementa segons `TAC` (`1024`, `16`, `64` o `256` cicles de CPU) i recarrega `TMA` (`0xFF06`) disparant IRQ `0x04`.
* **Port sèrie (`0xFF01`/`0xFF02`):** en escriure `0x81` a `SC`, el byte de `SB` es captura dins `serialLog` (protegit per `serialLock`) i, passats 4.096 cicles base, finalitza la transferència retornant `0xFF` i disparant IRQ `0x08`.
* **Joypad combinat:** les màscares actives a nivell baix del teclat (`kbDir`/`kbBtn`) i del comandament (`padDir`/`padBtn`) es fusionen amb `&` perquè convisquin sense anul·lar-se. `XInputReader` fa *fallback* (`xinput1_4` → `1_3` → `9_1_0`) i limita el re-escaneig a 1 Hz si no hi ha comandament.

---

## 6. La PPU DMG/CGB, CRAM RGB555 i GDMA/HDMA

La PPU dibuixa **144 línies visibles** + **10 línies de VBlank** (154 × 456 = **70.224 cicles base/fotograma**).

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Mode2 : LY 0..143
    Mode2 : Mode 2 - OAM Scan (80 cicles)
    Mode3 : Mode 3 - Drawing (172 cicles)
    Mode0 : Mode 0 - HBlank (204 cicles)
    Mode1 : Mode 1 - VBlank (LY 144..153)

    Mode2 --> Mode3 : 80 cicles
    Mode3 --> Mode0 : 252 cicles (RenderScanline + StepHdmaHBlank)
    Mode0 --> Mode2 : 456 cicles i LY < 144
    Mode0 --> Mode1 : 456 cicles i LY == 144 (CommitFrame + IRQ)
    Mode1 --> Mode2 : LY == 154 (LY = 0)
```

### Diferències clau del renderitzat CGB (`RenderScanlineCgb`)

1. **CRAM RGB555 i correcció LCD:** cada entrada de `bgPalRam[64]` i `objPalRam[64]` emmagatzema un color de 15 bits (`0bbbbbgggggrrrrr`). `RebuildCgbPaletteCaches()` precalcula `bgPalArgb[32]` i `objPalArgb[32]` aplicant opcionalment una matriu lineal que reprodueix els tons reals de la pantalla TFT reflectiva de la GBC en lloc dels colors RGB purs excessivament saturats.
2. **Atributs de fons i finestra (VRAM Banc 1):** cada cel·la del *tilemap* llegeix un byte d'atributs a `vram[0x2000 + mapOff]` que determina paleta BG (`0–7`), banc de *tile* (`0`/`1`), *X-Flip*, *Y-Flip* i prioritat BG-sobre-OBJ (bit 7).
3. **Prioritat d'sprites i `LCDC` bit 0:** en mode CGB els sprites **no s'ordenen per coordenada X** (mana sempre l'índex OAM `0..39`), i el bit 0 de `LCDC` no apaga el fons sinó que actua com a *master priority* (si és `0`, tots els sprites es dibuixen davant del fons).
4. **GDMA i HDMA (`0xFF51`–`0xFF55`):**
   * **GDMA (`HDMA5` bit 7 = `0`):** copia immediatament `((val & 0x7F) + 1) * 16` bytes cap al banc de VRAM actiu (o cancel·la un HDMA en curs).
   * **HDMA (`HDMA5` bit 7 = `1`):** a cada transició a Mode 0 amb `ly < 144`, `StepHdmaHBlank()` transfereix 16 bytes fins a esgotar el comptador.

Per mantenir vídeo estable sense tremolors, `GbCanvas` pinta des d'un doble *buffer* sincronitzat a VBlank sobre un `Bitmap` fixat amb `GCHandleType.Pinned`, amb *LCD Ghosting* *bitwise* i escalat enter exacte.

---

## 7. L'APU, `waveOut` i el Control Dinàmic de Freqüència

L'APU (`core/AudioAndInput.cs`) sintetitza els 4 canals coordinats per un *Frame Sequencer* a 512 Hz:
* **CH1/CH2:** ones quadrades amb 4 cicles de treball, envoltant i *sweep* (CH1).
* **CH3:** 32 mostres de 4 bits a `Wave RAM` (`0xFF30`–`0xFF3F`).
* **CH4:** registre LFSR de 15 o 7 bits.
* ***Boxcar downsampling* + filtre passa-alts d'1 pol:** redueix de 4,19 MHz a 44,1 kHz eliminant *aliasing* i *DC offset*.
* **`WaveOutPlayer` (`CALLBACK_NULL`):** 6 buffers circulars *pinned* de 512 mostres estèreo sobre `winmm.dll` inspeccionant `WHDR_DONE`, amb Control Dinàmic de Freqüència (±1,5% segons `GetQueuedCount()`).

---

## 8. Save States (`GBST v3`), `.sav` amb RTC de 48 bytes i JSON

### Format binari dels Save States (`.st1`–`.st5`)

| Bloc | Versió | Contingut |
| :--- | :---: | :--- |
| **Capçalera** | `v1`+ | `"GBST"` + `int32` (`3`; carrega `1`, `2` i `3`) + *hash* FNV-1a de la ROM. |
| **Estat DMG base** | `v1`+ | CPU, primers 8 KB VRAM/WRAM, ERAM, OAM, HRAM, IO, MBC, Timers, PPU, `frontBuffer` i APU. |
| **Port Sèrie** | `v2`+ | `serialSb`, `serialSc`, `serialTransferring`, `serialCycles`. |
| **Extensió CGB + RTC** | `v3` | VRAM Banc 1 (8 KB), WRAM Bancs 2–7 (24 KB), `cgbMode`, `doubleSpeed`, `speedSwitchArmed`, `vramBank`, `wramBank`, estat `HDMA`, `bgPalRam`/`objPalRam` (128 B), `bcps`/`ocps` i tots els registres + *timestamp* d'RTC. |

### Peu estàndard RTC de 48 bytes al final del `.sav`

Per a cartutxos MBC3+RTC (`0x0F`/`0x10`), `GetBatterySaveBytes()` afegeix després de la SRAM els **48 bytes estàndard** (`5 × uint32` registres vius + `5 × uint32` registres *latched* + `int64` *timestamp* Unix UTC). En carregar (`LoadBatterySaveBytes()`), accepta tant **48 bytes** com **44 bytes** (*timestamp* `uint32` antic) i fa avançar el rellotge automàticament segons el temps real transcorregut.

### Configuració JSON (`GameBoyDMG_config.json`)

```json
{
  "PaletteIndex": 0,
  "Volume": 0.75,
  "Muted": false,
  "FrameBlend": true,
  "IntegerScale": true,
  "VSync": true,
  "SmoothFilter": false,
  "SwapAB": false,
  "CgbColorCorrection": true,
  "PreferDmgForHybrid": false,
  "RecentRoms": [
    "C:\\ROMs\\PokemonCrystal.gbc",
    "C:\\ROMs\\TetrisDX.gbc"
  ]
}
```

---

## 9. Eines per a desenvolupadors adaptades a Game Boy Color

Totes les eines mantenen **cost pràcticament zero quan estan tancades** (darrere booleans volàtils) i **refresc a 20 Hz** (`devTimer.Interval = 50`).

* **Visor VRAM, Tilemaps i CRAM (`03-Dev-Vram.ps1`):** `RenderVramTiles` admet `bank` (`0`/`1` o `VBK` automàtic) i `cgbPalIdx` (`0..7`); `RenderTilemap` pinta el mapa de 256×256 amb els colors i *flips* del Banc 1; **`CgbPaletteCanvas`** mostra les 16 paletes CRAM (8 BG + 8 OBJ) en directe.
* **Consola del Port Sèrie (`04-Dev-Serial.ps1`):** actualitza la caixa només quan canvia `GetSerialTotalBytes()` o el mode ASCII/HEX.
* **Oscil·loscopi APU (`05-Dev-Scope.ps1`):** captura 4 *ring buffers* sense bloquejos de 256 mostres només quan la finestra és oberta, estabilitzant l'ona per creuament ascendent de zero.
* **Depurador CPU SM83 + `.sym` + Trace (`06-Dev-Cpu.ps1`):** *Breakpoints* i *Watchpoints* en arrays `bool[65536]` O(1), *Step Over* amb `tempBreakpoint`, anotació automàtica d'etiquetes `.sym` (RGBDS/GBDK/BGB), indicadors `VBK`, `SVBK`, `HW: CGB 1x/2x`, i gravació del Trace Logger amb prefix `1x`/`2x` sobre un `StreamWriter` amb *buffer* de 64 KB.
* **Editor Hexadecimal (`07-Dev-Hex.ps1`):** lectures sense efectes secundaris (`PeekByteInternal`), botons separats `WRAM0` (`$C000`) i `WRAMX` (`$D000`), resolució de noms `.sym` i escriptures `PokeByte` amb protecció `inPoke` contra falsos *watchpoints*.
* **Inspector OAM (`08-Dev-Oam.ps1`):** `OamCanvas` (40 sprites a 4× sobre transparència) renderitza en color real CGB fent servir el bit 3 (banc VRAM) i bits 0–2 (`OBP0–7`).
* **Cercador de RAM de 8 bancs WRAM i Cheats (`09-Dev-Cheats.ps1`):** guarda una llista `List<SearchHit>` amb parells `(Bank, Addr, PrevVal)` per escanejar els **32 KB complets de WRAM (`00:C000`–`07:DFFF`)** + `HRAM` (+ `ERAM`). `TryResolveBankedAddress` accepta `BB:AAAA`, adreces planes i noms `.sym` (resolent el seu banc WRAM). Els cheats actius congelen directament el banc assignat (`PokeRamBankedUnlocked`) i es desen en fitxers `.cht` de 5 camps (`ADDR|VAL|EN|LABEL|BANK`, retrocompatibles amb 4 camps).

---

## 10. La capa WinForms en PowerShell i flux de compilació

* **High-DPI:** `SetProcessDPIAware()` s'executa a `01-Config.ps1` abans d'instanciar controls.
* **Àmbit `$script:` obligatori en *callbacks*:** els *scriptblocks* d'esdeveniments WinForms a PowerShell s'executen fora del marc local de la funció que els va crear; tots els controls es guarden a `$script:*` abans de connectar esdeveniments i utilitzen `$s` (*sender*).
* **Compatibilitat C# 5 / UTF-8:** tots els `.cs` eviten sintaxi C# 6+ i literals no-ASCII perquè `csc.exe` (PowerShell 5.1) i Roslyn (PowerShell 7+) els compilin sense errors.
* **Recompilació en desenvolupament:** com que .NET no descarrega ensamblats compilats amb `Add-Type` dins d'una mateixa sessió, després d'editar qualsevol fitxer dins de `core/` cal provar l'emulador en un procés net (`powershell -NoProfile -ExecutionPolicy Bypass -File .\GameBoyCGB_Dev.ps1`).

---

## 11. Possibles ampliacions futures

1. **Selector de banc VRAM/WRAM a l'Editor Hexadecimal:** inspeccionar qualsevol dels 2 bancs de VRAM o 8 bancs de WRAM sense alterar `VBK` ni `SVBK`.
2. **Visor i editor d'RTC MBC3 al menú Dev:** consultar i ajustar manualment dia, hora, minut, segon i bit `Halt` en directe.
3. **PPU basada en Pixel FIFO:** suport per a efectes gràfics *mid-scanline* i precisió a nivell de *T-cycle*.