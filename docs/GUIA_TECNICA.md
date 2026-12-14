# Guia Tècnica Pas a Pas: Com funciona l'emulador de Game Boy DMG en PowerShell (`v8-Dev`)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Core](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Aquest manual desglossa l'arquitectura i el codi font de `GameBoyDMG_Dev.ps1` (`GbDmgV8Dev`) perquè puguis entendre, depurar i ampliar cada peça d'un emulador complet de consola de 8 bits amb suite de desenvolupament de 3 fases i zero dependències externes.

> **Nota d'autoria:** El codi d'aquest projecte i aquesta guia tècnica han estat creats per **Gemini**.

---

## Índex

1. [Arquitectura híbrida: PowerShell + C#](#1-arquitectura-híbrida-powershell--c)
2. [El cor del sistema: fils i sincronització (`EmulatorRunner`)](#2-el-cor-del-sistema-fils-i-sincronització-emulatorrunner)
3. [El bus de memòria, els MBC i el port sèrie](#3-el-bus-de-memòria-els-mbc-i-el-port-sèrie)
4. [La CPU Sharp SM83](#4-la-cpu-sharp-sm83)
5. [Timers i entrada combinada (Teclat + XInput)](#5-timers-i-entrada-combinada-teclat--xinput)
6. [La PPU i el vídeo sense tremolors (`GbCanvas`)](#6-la-ppu-i-el-vídeo-sense-tremolors-gbcanvas)
7. [L'APU, `waveOut` i el Control Dinàmic de Freqüència](#7-lapu-waveout-i-el-control-dinàmic-de-freqüència)
8. [Save States (`v1`/`v2`), persistència JSON i ROMs recents](#8-save-states-v1v2-persistència-json-i-roms-recents)
9. [Eines per a desenvolupadors (Fases 1, 2 i 3)](#9-eines-per-a-desenvolupadors-fases-1-2-i-3)
10. [La capa WinForms en PowerShell i gestió d'àmbits](#10-la-capa-winforms-en-powershell-i-gestió-dàmbits)
11. [Pròximes fronteres (Game Boy Color i precisió de cicle)](#11-pròximes-fronteres-game-boy-color-i-precisió-de-cicle)

---

## 1. Arquitectura híbrida: PowerShell + C#

La CPU original de la Game Boy (Sharp SM83) funciona a **4,194304 MHz** (~70.224 cicles per fotograma).

* **En PowerShell pur:** cada instrucció del script crea objectes .NET i passa per l'intèrpret, quedant-se en desenes de kHz —unes 100 vegades massa lent.
* **La solució híbrida (`Add-Type`):** en arrencar, PowerShell compila el bloc C# (`GbDmgV8Dev`) a codi màquina (JIT) en memòria en menys d'un segon. Així mantenim **un únic fitxer `.ps1` portable**, però el nucli d'emulació i tots els llenços gràfics corren a velocitat nativa de .NET.

### Repartiment de responsabilitats

```mermaid
flowchart LR
    subgraph PS["Capa PowerShell (Fil UI / WinForms)"]
        UI[Finestra principal, Menús i ROMs recents]
        CFG[Config JSON, .gb, .sav, .st1-.st5, .sym, .cht]
        DEV[7 Finestres Dev: VRAM, Sèrie, Scope, CPU, Hex, OAM, Cheats]
        DEVT[devTimer 50 ms / uiTimer 500 ms]
    end

    subgraph CS["Nucli C# compilat amb Add-Type (GbDmgV8Dev)"]
        RUN[EmulatorRunner - Fil dedicat]
        PAD[XInputReader]
        EMU[Emulator: CPU + Bus + PPU + Sèrie + Debug + Trace]
        APU[Apu: 4 Canals + Ring Buffers Scope]
        WAV[WaveOutPlayer - winmm.dll]
        CAN[GbCanvas + Vram/Tilemap/Oam/Scope Canvases]
    end

    UI -->|SetKey / Pause| EMU
    PAD -->|Poll| RUN
    RUN -->|RunFrame| EMU
    EMU -->|Step| APU
    APU -->|PushSample| WAV
    RUN -->|BeginInvoke| CAN
    DEVT -->|Snapshots 20 Hz| EMU
    DEVT -->|Scope 20 Hz| APU
    DEV -->|Step / BP / WP / Poke / Cheats| EMU
    CFG -->|LoadRom / SaveState / .sym / JSON| EMU
```

---

## 2. El cor del sistema: fils i sincronització (`EmulatorRunner`)

Executar un emulador amb `System.Windows.Forms.Timer` provoca *judder* perquè `WM_TIMER` té granularitat de ~15,6 ms i comparteix fil amb la UI.

`EmulatorRunner` ho resol amb sis mecanismes:

1. **Fil dedicat (`ThreadPriority.AboveNormal`):** desacobla l'emulació de la finestra WinForms.
2. **Rellotge d'alta resolució:** `timeBeginPeriod(1)` (`winmm.dll`) + `System.Diagnostics.Stopwatch`.
3. **VSync amb `DwmFlush()`:** sincronitza amb el compositor d'escriptori de Windows mantenint el pas de `1000.0 / 59.7275 ms`, estable en monitors de **60 Hz, 120 Hz o 144 Hz**.
4. **Repintat sense col·lapse (`Interlocked.Exchange`):** evita acumular peticions `BeginInvoke` si el fil UI està ocupat arrossegant una finestra.
5. **Aturada immediata per depuració:** després de cada `RunFrame`, el bucle comprova `if (emu.BreakTriggered) { Paused = true; continue; }` i el `devTimer` porta automàticament al davant el Depurador de CPU.
6. **Cadenats separats:** `emuLock` (estat CPU/memòria/PPU/depuració), `frameLock` (còpia de `frontBuffer`), `keyLock` (teclat + XInput) i `serialLock` (registre del port sèrie).

---

## 3. El bus de memòria, els MBC i el port sèrie

La Sharp SM83 adreça un espai lineal de **64 KB (`0x0000`–`0xFFFF`)**. Tota la interacció amb el maquinari passa per `ReadByte` i `WriteByte`.

### Mapa de memòria

| Rang | Mida | Component | Funció |
| :--- | :--- | :--- | :--- |
| `0x0000` – `0x3FFF` | 16 KB | **ROM Banc 0** | Codi fix del cartutx (vectors d'interrupció i capçalera `0x0100–0x014F`). |
| `0x4000` – `0x7FFF` | 16 KB | **ROM Banc N** | Finestra intercanviable controlada pel xip MBC. |
| `0x8000` – `0x9FFF` | 8 KB | **VRAM** | Gràfics (*tiles* `0x8000–0x97FF` i *tilemaps* `0x9800`/`0x9C00`). |
| `0xA000` – `0xBFFF` | 8 KB | **ERAM** | RAM externa del cartutx (sovint amb bateria per a `.sav`). |
| `0xC000` – `0xDFFF` | 8 KB | **WRAM** | RAM interna de treball de la consola. |
| `0xE000` – `0xFDFF` | ~7,5 KB | **Echo RAM** | Mirall exacte de la WRAM (`addr - 0xE000`). |
| `0xFE00` – `0xFE9F` | 160 B | **OAM** | Taula d'atributs dels 40 *sprites* (4 bytes per sprite). |
| `0xFF00` – `0xFF7F` | 128 B | **Registres I/O** | Joypad (`FF00`), Sèrie (`FF01–FF02`), Timers (`FF04–FF07`), APU (`FF10–FF3F`), PPU (`FF40–FF4B`). |
| `0xFF80` – `0xFFFE` | 127 B | **HRAM** | RAM ràpida accessible durant DMA. |
| `0xFFFF` | 1 B | **IE** | *Interrupt Enable*: màscara global d'interrupcions permeses. |

### Controladors de cartutx (MBC) i auto-desat `.sav`

Escriure a `0x0000`–`0x7FFF` envia ordres al controlador del cartutx (`WriteMbc`):
* **MBC0 (`ROM ONLY`):** fins a 32 KB plans.
* **MBC1:** canvi de banc ROM (`0x2000–0x3FFF`), RAM (`0x4000–0x5FFF`) i mode (`0x6000–0x7FFF`).
* **MBC2:** 512 × 4 bits de RAM integrada; el bit 8 de l'adreça (`addr & 0x0100`) decideix entre habilitar RAM o canviar banc de ROM.
* **MBC3:** fins a 128 bancs de ROM (2 MB) i 4 bancs de RAM.
* **MBC5:** bancs de ROM de 9 bits (fins a 8 MB, admetent el banc 0 a la zona alta).

Quan un joc amb bateria escriu a ERAM, es marca `ramDirty = true` i `lastRamWriteTick`. El `uiTimer` crida `ConsumeDirtySaveRam(1500)` cada 500 ms: si fa ≥1,5 s que no hi ha noves escriptures, desa el fitxer `.sav` en calent a disc.

### Port Sèrie (`0xFF01` SB / `0xFF02` SC)

Quan un programa escriu `0x81` a `SC` (`0xFF02`), `WriteIO` captura el byte present a `SB` (`0xFF01`) dins de `serialLog` (protegit per `serialLock`) i inicia un compte enrere de **4.096 T-cycles**. En acabar, `UpdateSerial()` posa a 0 el bit 7 de `SC`, carrega `0xFF` a `SB` i dispara la interrupció Serial (`ifReg |= 0x08`).

---

## 4. La CPU Sharp SM83

La SM83 disposa de 8 registres de 8 bits combinables en parelles de 16 bits (`AF`, `BC`, `DE`, `HL`), més `SP` i `PC`. El registre `F` emmagatzema els 4 *flags* als bits superiors:

| Bit | Nom | Significat |
| :---: | :---: | :--- |
| 7 (`0x80`) | **Z (Zero)** | El resultat ha estat 0. |
| 6 (`0x40`) | **N (Subtract)** | L'última operació ha estat una resta (usat per `DAA`). |
| 5 (`0x20`) | **H (Half-Carry)** | Arrossegament del bit 3 al bit 4. |
| 4 (`0x10`) | **C (Carry)** | Desbordament fora de 8 o 16 bits. |

`ResetInternal()` inicialitza els registres en l'estat exacte posterior a la Boot ROM oficial (`PC = 0x0100`, `SP = 0xFFFE`, `A = 0x01`, `F = 0xB0`).

Cada crida a `StepCpu()` desa `currentOpPc = PC` (per informar l'origen d'un *watchpoint*), comprova `HALT`, prioritza les 5 interrupcions (`0x0040` VBlank, `0x0048` STAT, `0x0050` Timer, `0x0058` Serial, `0x0060` Joypad), bolca la línia de traça si `traceEnabled` és actiu, executa l'*opcode* (`ExecOpcode` o `ExecCb`) i aplica el retard d'1 instrucció de `EI` mitjançant `eiPending`.

---

## 5. Timers i entrada combinada (Teclat + XInput)

* **`DIV` (`0xFF04`):** byte alt d'un comptador de 16 bits (`divCounter`) que incrementa a cada cicle; escriure-hi el posa a zero.
* **`TIMA` (`0xFF05`):** avança segons el divisor seleccionat a `TAC` (`1024`, `16`, `64` o `256` cicles); en desbordar, recarrega `TMA` (`0xFF06`) i dispara l'IRQ de Timer.

Els botons funcionen en **lògica activa a nivell baix** (`0` = premut, `1` = lliure). Teclat i XInput escriuen màscares separades que es combinen amb una AND binària (`kb & pad`) perquè convisquin sense trepitjar-se. `XInputReader` fa *fallback* automàtic (`xinput1_4.dll` → `1_3` → `9_1_0`) i limita el re-escaneig a 1 cop/segon si no hi ha comandament connectat.

---

## 6. La PPU i el vídeo sense tremolors (`GbCanvas`)

La PPU dibuixa **144 línies visibles** + **10 línies de VBlank** (154 × 456 = **70.224 cicles/fotograma**).

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Mode2 : LY 0..143
    Mode2 : Mode 2 - OAM Scan (80 cicles)
    Mode3 : Mode 3 - Drawing (172 cicles)
    Mode0 : Mode 0 - HBlank (204 cicles)
    Mode1 : Mode 1 - VBlank (LY 144..153)

    Mode2 --> Mode3 : 80 cicles
    Mode3 --> Mode0 : 252 cicles (RenderScanline)
    Mode0 --> Mode2 : 456 cicles i LY < 144
    Mode0 --> Mode1 : 456 cicles i LY == 144 (CommitFrame + IRQ)
    Mode1 --> Mode2 : LY == 154 (LY = 0)
```

`RenderScanline()` compon les 3 capes (**Background**, **Window** amb `winLine`, i fins a 10 **Sprites** ordenats per X), respectant les banderes de depuració `LayerBg`, `LayerWin` i `LayerObj` sense alterar l'avanç intern de `winLine`.

Per eliminar tremolors i *tearing*:
1. **Doble *buffer* a VBlank:** pinta a `backBuffer` i només copia a `frontBuffer` en completar `LY == 144` (amb tolerància `lcdOffFrames >= 3` contra flaixos blancs).
2. **Memòria *pinned* a `GbCanvas`:** `Bitmap` sobre `int[] Pixels` fixat amb `GCHandleType.Pinned` + `ControlStyles.Opaque`.
3. **Escalat enter exacte (`IntegerScale`)** i ***LCD Ghosting* *bitwise*** (fusió 50/50 dels 3 canals RGB en una operació).

---

## 7. L'APU, `waveOut` i el Control Dinàmic de Freqüència

L'APU genera so cicle a cicle coordinat amb un **Frame Sequencer a 512 Hz** (cada 8.192 cicles):

| Canal | Tipus d'ona | Característiques clau |
| :--- | :--- | :--- |
| **CH1** | Quadrada + *Sweep* | 4 cicles de treball (`DutyTable`), envoltant i escombrat de freqüència (`NR10`). |
| **CH2** | Quadrada | Igual que CH1 sense *sweep*. |
| **CH3** | *Wave RAM* | 32 mostres de 4 bits emmagatzemades a `0xFF30–0xFF3F`. |
| **CH4** | Soroll (*Noise*) | Registre **LFSR** de 15 o 7 bits. |

* ***Boxcar downsampling*:** promitja totes les lectures dins cada finestra de ~95,11 cicles (`4194304 / 44100`).
* **Filtre passa-alts d'1 pol:** elimina el *DC offset* i els clics secs en activar/desactivar DACs.
* **`WaveOutPlayer` (`CALLBACK_NULL`):** 6 buffers circulars *pinned* de 512 mostres estèreo sobre `winmm.dll`, inspeccionant `WHDR_DONE` (`0x01`).
* **Control Dinàmic de Freqüència (DRC):** ajusta els cicles per mostra en un ±1,5% segons `GetQueuedCount()` per sincronitzar els 59,7275 Hz de la consola amb monitors de 60 Hz.

---

## 8. Save States (`v1`/`v2`), persistència JSON i ROMs recents

### Format binari dels Save States (`.st1`–`.st5`)

| Camp | Mida | Contingut |
| :--- | :--- | :--- |
| **Magic + Versió** | 8 bytes | `"GBST"` + `int32` (`2`; el carregador accepta `1` i `2`). |
| **ROM Hash** | `uint32` | Hash **FNV-1a** de la ROM; impedeix carregar l'estat d'un altre joc. |
| **CPU + Memòria** | Variable | Registres, `VRAM`, `ERAM`, `WRAM`, `OAM`, `HRAM`, `IO`, `IE`, `IF`. |
| **MBC + Timers + PPU** | ~92 KB | Bancs, comptadors, registres LCD i `frontBuffer` complet (160×144 `int32`). |
| **APU + Port Sèrie (`v2`)** | ~247 B | Estat complet dels 4 canals + registres i temporitzador del port sèrie. |

### Configuració d'usuari (`GameBoyDMG_config.json`)

Desada a `$PSScriptRoot` (o `AppDomain.BaseDirectory` en compilació `ps2exe`) cada cop que es modifica una preferència, es carrega una ROM o es tanca l'aplicació. L'array `RecentRoms` es serialitza sempre amb `@(...)` per garantir un array JSON vàlid a PowerShell 5.1/7+ i es limita a les **4 últimes ROMs** sense duplicats (eliminant automàticament del menú qualsevol fitxer inexistent):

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
  "RecentRoms": [
    "C:\\ROMs\\Tetris.gb",
    "C:\\ROMs\\SuperMarioLand.gb"
  ]
}
```

---

## 9. Eines per a desenvolupadors (Fases 1, 2 i 3)

Totes les eines segueixen dues regles d'or: **cost pràcticament zero quan estan tancades** i **refresc desacoblat a 20 Hz** (`devTimer.Interval = 50`).

### Fase 1: Visibilitat (PPU, Sèrie i APU)

* **Visor VRAM i Tilemaps (`VramTilesCanvas` i `TilemapCanvas`):** llenços WinForms sobre memòria *pinned*. Mostren els 384 *tiles* (`128×192` a 2×) amb separadors de blocs (`0x8000`/`0x8800`/`0x9000`) i el mapa de 32×32 (`256×256` a 2×) amb el *viewport* `SCX`/`SCY` partit en fer *wrap-around*.
* **Consola del Port Sèrie:** consulta `GetSerialTotalBytes()` i només reconstrueix el text quan arriba un byte nou o es commuta ASCII/HEX.
* **Oscil·loscopi APU (`ApuScopeCanvas`):** quan `ScopeCaptureEnabled` és `true`, `Apu.Step` grava cada mostra dels 4 canals en 4 *ring buffers* de 256 mostres sense bloquejos (`scopeWritePos`). El dibuix estabilitza l'ona cercant el primer creuament ascendent per zero (`data[i] <= 0 && data[i+1] > 0`).

### Fase 2: Depuració interactiva (CPU i Memòria)

* **Breakpoints i Watchpoints O(1):** dos arrays directes `bool[65536]` (`execBreakpoints` i `writeWatchpoints`) darrere de dos booleans volàtils (`hasBreakpoints`, `hasWatchpoints`).
* **Step Over no bloquejant (`PrepareStepOver`):** si l'*opcode* actual és `CALL` o `RST`, posa un `tempBreakpoint` a `PC + len` i reprèn el fil d'emulació fins al retorn.
* **Lectures sense efectes secundaris (`PeekByteInternal`) i `PokeByteUnlocked`:** tant el desassemblador com l'Editor Hexadecimal llegeixen sense alterar registres, i `PokeByte` activa `inPoke = true` dins d'un `try/finally` perquè editar un byte no dispari un fals *watchpoint*.

### Fase 3: Símbols, OAM, Cheats i Trace Logger

* **Carregador de símbols `.sym` (`LoadSymText` / `TryResolveAddress`):** analitza el format estàndard `BB:AAAA NomSimbol` (RGBDS, GBDK, BGB) indexant per `(bank << 16) | addr` i en un diccionari invers insensible a majúscules.
  * El desassemblador insereix capçaleres `; --- NomFuncio: ---` sobre cada etiqueta i comenta automàticament els destins de `JP`, `CALL`, `JR`, `LD` i `LDH`.
  * `Parse-HexUInt16` delega directament a `TryResolveAddress`, de manera que qualsevol caixa d'adreça (Desassemblador, Breakpoints, Watchpoints, Editor Hex i Cheats) accepta noms simbòlics.
* **Inspector d'OAM (`OamCanvas` + `RenderOamSheet`):** dibuixa els 40 sprites en una graella de 8×5 (`64×80` escalat a 4× = `256×320`) sobre un fons quadriculat de transparència, aplicant alçada `8×8`/`8×16`, `XFlip`/`YFlip` i paleta `OBP0`/`OBP1`, al costat de la taula completa en directe.
* **Cercador de RAM i Cheats (`RamSearchNew` / `RamSearchFilter` / `ApplyCheatsInternal`):** manté una llista `List<ushort>` de candidats i una instantània `byte[65536]` de l'escaneig anterior sobre `WRAM` (`0xC000–0xDFFF`), `HRAM` (`0xFF80–0xFFFE`) i opcionalment `ERAM`. Els cheats actius s'apliquen a l'inici de `RunFrame` via `PokeByteUnlocked` amb `inPoke = true` per no provocar reentrades a `emuLock` ni disparar *watchpoints*. Es poden desar i recarregar en format text `.cht` (`ADDR|VAL|EN|LABEL`).
* **Trace Logger de CPU (`StartTrace` / `WriteTraceLineInternal`):** escriu en un `StreamWriter` amb *buffer* de **64 KB** la línia completa (`Bank:PC | Bytes | Instrucció | AF BC DE HL SP LY`) just abans d'executar cada instrucció a `StepCpu()`, i fa `Flush`/`Dispose` netament en aturar-lo o tancar l'emulador.

---

## 10. La capa WinForms en PowerShell i gestió d'àmbits

* **High-DPI:** crida `[GbDmgV8Dev.NativeMethods]::SetProcessDPIAware()` abans de crear controls.
* **Paletes en RGB de 24 bits (`0xE0F8D0`):** evita que PowerShell interpreti literals `0xFF...` com a `Int32` negatius.
* **Àmbit `$script:` obligatori en *callbacks*:** a PowerShell, els *scriptblocks* registrats com a esdeveniments WinForms (`Add_Click`, `Add_MouseMove`, `Add_KeyDown`) s'executen fora del marc local de la funció que els va crear. Totes les finestres Dev guarden els seus controls a variables `$script:*` abans de connectar esdeveniments i utilitzen el paràmetre `$s` (*sender*).
* **Ordre d'inicialització dels menús:** els submenús construïts dinàmicament (com `$script:mRecent`) s'han d'instanciar abans d'invocar `DropDownItems.AddRange(...)` i abans d'omplir-los amb `Update-RecentRomsMenu`.
* **Finestres no modals persistents:** els 7 diàlegs Dev cancel·len `FormClosing` amb `$e.Cancel = $true; $s.Hide()` mentre `$script:isShuttingDown` és fals, preservant la seva posició i estat durant tota la sessió.

---

## 11. Pròximes fronteres (Game Boy Color i precisió de cicle)

Amb les 3 fases de desenvolupament completades per a DMG-01, les ampliacions naturals següents són:

1. **Mode Game Boy Color (CGB):** 2 bancs de VRAM (`VBK` a `0xFF4F`), 8 bancs de WRAM (`SVBK` a `0xFF70`), paletes RGB de 15 bits (`BCPS`/`BCPD`, `OCPS`/`OCPD`), HDMA/GDMA (`0xFF51–0xFF55`) i mode de doble velocitat (`KEY1` a `0xFF4D`).
2. **PPU per píxel (Pixel FIFO):** substituir el renderitzat per *scanline* per una cua FIFO de píxels per suportar efectes *mid-scanline* (canvis de paleta o `SCX` dins la mateixa línia).
3. **Rellotge en temps real (MBC3 RTC):** persistir els registres de segons/minuts/hores/dies i el *timestamp* Unix al final del fitxer `.sav`.