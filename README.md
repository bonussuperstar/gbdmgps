# gbdmgps - Game Boy DMG Emulator in PowerShell

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero%20(Standalone)-2EA44F)
![Architecture](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![Codi per Gemini](https://img.shields.io/badge/Codi%20creat%20per-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Emulador complet de **Nintendo Game Boy (DMG-01)** contingut en **un únic script autònom de PowerShell (`GameBoyDMG.ps1`)**, sense dependències externes, sense DLL de tercers i compatible tant amb **Windows PowerShell 5.1** com amb **PowerShell 7+**.

Combina la rapidesa del compilador JIT de .NET per emular el maquinari a 60 FPS reals amb la senzillesa de WinForms per a la interfície d'escriptori.

---

## Característiques principals

* **Fitxer únic i zero dependències:** tot el codi (CPU, PPU, APU, sortida d'àudio nativa i interfície gràfica) viu dins d'un sol `.ps1`.
* **CPU Sharp SM83 completa:** suport per als 256 *opcodes* base i els 256 *opcodes* amb prefix `0xCB`, gestió de *flags* (`DAA`, `ADD SP, r8`), `HALT`, retard d'`EI` i les 5 interrupcions de maquinari.
* **PPU per *scanline* (160×144):** capes *Background*, *Window* (amb comptador de línia intern) i fins a 40 *Sprites* (8×8 i 8×16, límit de 10 per línia, prioritat DMG per coordenada X i índex OAM), DMA (`0xFF46`) i interrupcions `STAT`/`LYC`.
* **APU de 4 canals en temps real:** síntesi completa dels canals *Pulse+Sweep*, *Pulse*, *Wave RAM* i *Noise (LFSR)* amb sortida PCM estèreo a 44.100 Hz / 16 bits via `winmm.dll`.
* **Controladors de cartutx (MBC):** compatibilitat amb **ROM-Only**, **MBC1**, **MBC3** (sense rellotge RTC) i **MBC5**, cobrint la gran majoria del catàleg comercial de Game Boy.
* **Desat automàtic de partides (`.sav`):** càrrega i escriptura automàtica de la RAM amb bateria al costat del fitxer `.gb`.
* **Vídeo estable sense *tearing* ni tremolors:** sincronització a VBlank amb doble *buffer*, VSync via `DwmFlush`, escalat enter exacte (`1×`–`4×+`), *LCD Ghosting* (anti-parpelleig de 30 Hz) i suport High-DPI.
* **Arrossegar i deixar anar:** obre qualsevol ROM `.gb` arrossegant-la directament sobre la finestra.

---

## Com funciona per dins (Arquitectura)

PowerShell pur interpretat té una sobrecàrrega per instrucció que el limita a unes desenes de kHz efectius —insuficient per a una CPU de 4,19 MHz. Per superar aquest límit mantenint un únic fitxer portable, l'script aplica una arquitectura híbrida en dues capes:

1. **Nucli compilat en C# (`Add-Type`):** en arrencar, PowerShell compila en memòria el bloc de C# (`GbDmgV4`), executant el bucle d'emulació a velocitat nativa del JIT de .NET.
2. **Capa d'interfície i gestió en PowerShell:** crea la finestra WinForms, els menús, el mapatge de teclat, les paletes, el diàleg d'arxius i la persistència dels `.sav`.

### Desglossament de cada classe i subsistema

| Component | Què fa i com està implementat |
| :--- | :--- |
| **`Emulator`** | Nucli central de la màquina. Gestiona la CPU Sharp SM83, el bus de memòria (`ROM`, `VRAM`, `ERAM`, `WRAM`, `OAM`, `HRAM`, `I/O`), els *mappers* MBC, els temporitzadors (`DIV`, `TIMA`, `TMA`, `TAC`), el joypad (actiu a nivell baix) i la PPU. Executa l'emulació fins a assolir cada **VBlank complet (`LY == 144`)** per evitar fotogrames partits. |
| **`Apu`** | Emula el xip de so (`0xFF10`–`0xFF3F`). Un *Frame Sequencer* a 512 Hz (cada 8.192 cicles) coordina durades, escombrat de freqüència (*sweep*) i envoltants de volum. Mescla els 4 canals en estèreo (`NR50`/`NR51`), aplica mostreig per mitjana (*boxcar downsampling* de 4,19 MHz a 44,1 kHz) i passa el senyal per un **filtre passa-alts d'1 pol** per eliminar el *DC offset* i els clics secs. |
| **`WaveOutPlayer`** | Reproductor PCM natiu sobre `winmm.dll` (`waveOutOpen`, `waveOutPrepareHeader`, `waveOutWrite`) mitjançant P/Invoke i `CALLBACK_NULL`. Reserva **6 buffers circulars fixats en memòria (`GCHandleType.Pinned`)** de 512 mostres estèreo (~11,6 ms/buffer) per enviar àudio continu sense bloquejar ni dependre de llibreries externes. Inclou un generador de to de prova de 440 Hz i telemetria d'errors. |
| **`GbCanvas`** | Subclasse de `System.Windows.Forms.Panel` optimitzada per a vídeo. Construeix un `Bitmap` directament sobre un array `int[]` fixat amb `GCHandle` (`PixelFormat.Format32bppRgb`), eliminant `LockBits` i `Marshal.Copy` en cada fotograma. Activa `ControlStyles.Opaque` i `OptimizedDoubleBuffer` per dibuixar sense parpelleig de fons. |
| **`EmulatorRunner`** | Fil de fons dedicat (`ThreadPriority.AboveNormal`) que desacobla completament l'emulació del fil de la interfície. Governa la velocitat a **59,7275 FPS** combinant `Stopwatch`, `timeBeginPeriod(1)` i `DwmFlush` (VSync del compositor de Windows). |
| **Control Dinàmic de Freqüència (DRC)** | Com que la Game Boy funciona a 59,73 Hz i els monitors moderns a 60/120/144 Hz, el corredor ajusta dinàmicament el rati de cicles per mostra de l'APU en un **±1,5%** segons l'ocupació de la cua de `waveOut` (objectiu: 2–3 buffers en cua). Això manté el VSync de vídeo perfecte sense talls ni espetecs d'àudio. |
| **Doble *buffer* i *LCD Ghosting*** | La PPU escriu sobre un `backBuffer` intern i només el bolca al `frontBuffer` en acabar la línia 144. Si un joc apaga l'LCD breument per actualitzar gràfics, es manté l'últim fotograma estable per evitar flaixos blancs. Opcionalment, es mescla el fotograma actual amb l'anterior (`50/50`) per reproduir la inèrcia de l'LCD original i eliminar el parpelleig dels sprites a 30 Hz. |

---

## Requisits

* **Sistema operatiu:** Windows 10 o Windows 11.
* **Intèrpret:** Windows PowerShell 5.1 (inclòs per defecte a Windows) o PowerShell 7+.
* **ROMs:** fitxers `.gb` obtinguts legalment (no inclosos en aquest repositori).

---

## Ús

### 1. Clonar o descarregar el repositori

```powershell
git clone [https://github.com/kamencesc/GameBoyDMG-PowerShell.git](https://github.com/kamencesc/GameBoyDMG-PowerShell.git)
cd GameBoyDMG-PowerShell
```

### 2. Executar l'emulador

```powershell
# Obrir la finestra buida i arrossegar-hi una ROM .gb (o usar Arxiu -> Obrir ROM)
.\GameBoyDMG.ps1

# O carregar una ROM directament des de la línia d'ordres
.\GameBoyDMG.ps1 -RomPath "C:\ROMs\Tetris.gb"
```

> Si Windows bloqueja l'execució de scripts locals per política de seguretat, pots executar-lo puntualment amb:
> ```powershell
> powershell -ExecutionPolicy Bypass -File .\GameBoyDMG.ps1
> ```

---

## Controls i dreceres de teclat

### Comandament (Game Boy)

| Botó Game Boy | Tecles |
| :--- | :--- |
| **Creueta (D-Pad)** | Fletxes (`↑ ↓ ← →`) o `W A S D` |
| **Botó A** | `Z` o `J` |
| **Botó B** | `X` o `K` |
| **Start** | `Enter` |
| **Select** | `Shift` o `Backspace` |

### Emulador, Vídeo i Àudio

| Tecla | Funció |
| :--- | :--- |
| `Ctrl + O` | Obrir una ROM (`.gb`) |
| `P` | Pausa / Reprendre |
| `R` | Reiniciar la consola |
| `Espai` (mantenir) | Mode Turbo (`×3` velocitat) |
| `F1` – `F4` | Canviar paleta de color (DMG Verd, Pocket, LCD BGB, Blanc i Negre) |
| `F5` | Activar / desactivar **LCD Ghosting** (anti-parpelleig 30 Hz) |
| `F6` | Activar / desactivar **Escalat enter exacte** (`1×`, `2×`, `3×`, `4×`...) |
| `F7` | Activar / desactivar **VSync (`DwmFlush`)** |
| `F8` | Commutar entre **píxels nítids (*Nearest Neighbor*)** i **filtre bilineal** |
| `M` | Silenciar / Activar so |
| `+` / `-` | Pujar / Baixar volum |

---

## Opcions de menú i diagnòstic

* **Arxiu:** obrir ROM, reiniciar, pausar i sortir (en sortir o canviar de joc es desa automàticament la memòria `.sav` si el cartutx disposa de bateria).
* **Vídeo:** accés ràpid a *LCD Ghosting*, *Escalat enter*, *VSync* i *Filtre suau*.
* **Àudio:**
  * Control de volum i silenci.
  * **Commutadors independents per canal (`CH1`–`CH4`):** permet silenciar o aïllar cada canal del xip de so en directe.
  * **Provar so (to 440 Hz):** envia una ona sinusoidal directa a `waveOut` per validar el dispositiu d'àudio de Windows sense necessitat de carregar cap ROM.
  * **Diagnòstic d'àudio:** mostra el nombre de dispositius detectats, codis d'error de `winmm.dll`, buffers enviats/en cua, pic PCM i l'estat en temps real dels registres `NR50`/`NR51`/`NR52` i dels 4 canals.
* **Paleta:** selecció de 4 esquemes de color monocroms de 4 tons.

---

## Limitacions conegudes

* **Només Game Boy clàssica (DMG):** no implementa les extensions de doble velocitat ni les paletes de color pròpies de Game Boy Color (les ROMs híbrides `.gbc` compatibles enrere sí que funcionen en mode DMG).
* **PPU per *scanline*:** no emula efectes de canvi de registres a meitat de línia (*mid-scanline effects*) propis d'algunes demos tècniques.
* **Sense MBC2 ni RTC:** els cartutxos MBC3 amb rellotge en temps real (com *Pokémon Gold/Silver*) funcionen però retornen un *stub* fix al llegir els registres RTC.
* **Sense Cable Link (Port Sèrie):** el port sèrie no està emulat.

---

## Avís legal

Aquest projecte té una finalitat exclusivament educativa i tècnica. No inclou ni distribueix ROMs ni el *Boot ROM* original de Nintendo. "Game Boy" és una marca registrada de Nintendo Co., Ltd.
