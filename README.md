# Game Boy DMG Emulator in PowerShell (v5)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero%20(Standalone)-2EA44F)
![Architecture](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Emulador complet de **Nintendo Game Boy (DMG-01)** contingut en **un únic script autònom de PowerShell (`GameBoyDMG.ps1`)**, sense dependències externes, sense DLL de tercers i compatible tant amb **Windows PowerShell 5.1** com amb **PowerShell 7+**.

> **Nota d'autoria:** El codi d'aquest projecte i la seva documentació tècnica han estat creats per **Gemini**.

---

## Característiques principals

* **Fitxer únic i zero dependències:** tot el maquinari emulat (CPU, PPU, APU, XInput, sortida d'àudio nativa i interfície WinForms) viu dins d'un sol `.ps1`.
* **CPU Sharp SM83 completa:** suport per als 256 *opcodes* base i els 256 *opcodes* amb prefix `0xCB`, gestió exacta de *flags* (`DAA`, `ADD SP, r8`), `HALT`, retard d'`EI` i les 5 interrupcions de maquinari.
* **PPU per *scanline* (160×144):** capes *Background*, *Window* (amb comptador de línia intern) i fins a 40 *Sprites* (8×8 i 8×16, límit de 10 per línia, prioritat DMG per coordenada X i índex OAM), DMA (`0xFF46`) i interrupcions `STAT`/`LYC`.
* **APU de 4 canals en temps real:** síntesi completa dels canals *Pulse+Sweep*, *Pulse*, *Wave RAM* i *Noise (LFSR)* amb sortida PCM estèreo a 44.100 Hz / 16 bits via `winmm.dll` (`CALLBACK_NULL`), filtre passa-alts i diagnòstic d'àudio integrat.
* **Controladors de cartutx (MBC):** compatibilitat amb **ROM-Only**, **MBC1**, **MBC2** (512 × 4 bits integrats), **MBC3** (sense RTC) i **MBC5**.
* **Auto-desat en calent de bateria (`.sav`):** carrega automàticament la partida en obrir la ROM i desa els canvis a disc ~1,5 segons després de cada escriptura del joc a la RAM de bateria (a més de desar en tancar o canviar de joc).
* **Save States de 5 ranures (`.st1`–`.st5`):** congela i restaura l'estat complet de la màquina (CPU, memòria, MBC, timers, PPU, *framebuffer* i APU) amb validació per *hash* FNV-1a de la ROM.
* **Comandament USB/Bluetooth via XInput:** detecció automàtica (`xinput1_4.dll` → `1_3` → `9_1_0`), convivència simultània amb teclat sense conflictes i mode de botons intercanviable (**Xbox** o **estil Nintendo**).
* **Vídeo estable sense tremolors ni *tearing*:** doble *buffer* sincronitzat a VBlank (`LY == 144`), VSync via `DwmFlush`, escalat enter exacte (`1×`–`4×+`), *LCD Ghosting* (anti-parpelleig 30 Hz), suport High-DPI i barra d'estat en tema fosc d'alt contrast.
* **Arrossegar i deixar anar:** obre qualsevol ROM `.gb` arrossegant-la directament sobre la finestra.

---

## Com funciona per dins (Arquitectura)

PowerShell pur interpretat té una sobrecàrrega per instrucció que el limita a unes desenes de kHz efectius —insuficient per a una CPU de 4,19 MHz. Per resoldre-ho mantenint un sol fitxer portable, l'script empra una arquitectura híbrida en dues capes:

1. **Nucli compilat en C# (`Add-Type`):** en arrencar, PowerShell compila en memòria el bloc C# (`GbDmgV5`), executant l'emulació a velocitat nativa del JIT de .NET.
2. **Capa d'interfície en PowerShell:** construeix la finestra WinForms, els menús, les paletes, el diàleg d'arxius i la persistència dels fitxers `.sav` i `.st1`–`.st5`.

| Component | Funció i implementació |
| :--- | :--- |
| **`Emulator`** | Nucli de la consola: CPU Sharp SM83, bus de 64 KB, *mappers* MBC0/1/2/3/5, timers (`DIV`/`TIMA`/`TMA`/`TAC`), joypad combinat (teclat + XInput), PPU per *scanline* amb doble *buffer* a VBlank i serialització binària de Save States (amb *hash* FNV-1a). |
| **`Apu`** | Xip de so (`0xFF10`–`0xFF3F`) amb *Frame Sequencer* a 512 Hz, mescla estèreo (`NR50`/`NR51`), mostreig per mitjana (*boxcar downsampling* 4,19 MHz → 44,1 kHz) i filtre passa-alts d'1 pol per eliminar clics i *DC offset*. |
| **`WaveOutPlayer`** | Sortida PCM nativa via P/Invoke a `winmm.dll` amb `CALLBACK_NULL` i 6 buffers circulars fixats en memòria (`GCHandleType.Pinned`, 512 mostres estèreo/buffer). Inclou generador de to de prova de 440 Hz i diagnòstic d'errors. |
| **`XInputReader`** | Lector natiu de comandaments amb detecció automàtica de versió de DLL (`1.4`/`1.3`/`9.1.0`), suport de D-Pad, stick analògic esquerre, gatell de turbo (`RT`/`RB`) i re-escaneig de baix consum quan no hi ha comandament connectat. |
| **`GbCanvas`** | Subclasse de `Panel` amb un `Bitmap` recolzat directament en un array `int[]` fixat (`GCHandle`), eliminant `LockBits`/`Marshal.Copy` en cada fotograma i evitant el parpelleig de fons amb `ControlStyles.Opaque`. |
| **`EmulatorRunner`** | Fil dedicat (`ThreadPriority.AboveNormal`) sincronitzat a **59,7275 FPS** amb `Stopwatch`, `timeBeginPeriod(1)` i `DwmFlush` (VSync). Aplica **Control Dinàmic de Freqüència (±1,5%)** segons l'ocupació de la cua d'àudio per evitar talls en monitors de 60/120/144 Hz. |

---

## Documentació tècnica pas a pas

Si vols entendre en profunditat què fa cada classe, el mapa de memòria, els diagrames d'estats i el perquè de cada decisió de disseny:

* **Markdown directe al repositori:** [`docs/GUIA_TECNICA.md`](docs/GUIA_TECNICA.md)
* **Visor web (GitHub Pages):** la carpeta [`docs/`](docs/index.html) inclou una aplicació web lleugera amb índex lateral filtrable, mode fosc/clar, ressaltat de sintaxi i renderitzat de diagrames Mermaid directament des del `.md`.

---

## Requisits i ús

* **Sistema operatiu:** Windows 10 o Windows 11.
* **Intèrpret:** Windows PowerShell 5.1 (inclòs a Windows) o PowerShell 7+.
* **ROMs:** fitxers `.gb` obtinguts legalment (no inclosos en aquest repositori).

### Executar l'emulador

```powershell
# Clonar el repositori
git clone [https://github.com/kamencesc/GameBoyDMG-PowerShell.git](https://github.com/kamencesc/GameBoyDMG-PowerShell.git)
cd GameBoyDMG-PowerShell

# Obrir buit i arrossegar-hi una ROM .gb (o Arxiu -> Obrir ROM)
.\GameBoyDMG.ps1

# O carregar una ROM directament des de la consola
.\GameBoyDMG.ps1 -RomPath "C:\ROMs\Tetris.gb"
```

> Si Windows bloqueja l'execució de scripts locals per política de seguretat, executa'l puntualment amb:
> ```powershell
> powershell -ExecutionPolicy Bypass -File .\GameBoyDMG.ps1
> ```

---

## Controls i dreceres

### Joc (Teclat i Comandament XInput)

Teclat i comandament es poden fer servir simultàniament sense trepitjar-se.

| Game Boy | Teclat | Comandament XInput (Xbox / compatible) |
| :--- | :--- | :--- |
| **Creueta (D-Pad)** | Fletxes (`↑ ↓ ← →`) o `W A S D` | D-Pad o Stick analògic esquerre |
| **Botó A** | `Z` o `J` | `A` o `Y` *(invertible a estil Nintendo)* |
| **Botó B** | `X` o `K` | `B` o `X` *(invertible a estil Nintendo)* |
| **Start** | `Enter` | `Start` (`Menu`) |
| **Select** | `Shift` o `Backspace` | `Back` (`View`) |
| **Turbo (`×3`)** | Mantenir `Espai` | Mantenir gatell dret (`RT`) o `RB` |

### Emulador, Save States, Vídeo i Àudio

| Tecla | Funció |
| :--- | :--- |
| `Ctrl + O` | Obrir ROM (`.gb`) |
| `P` / `R` | Pausa / Reiniciar consola |
| `F9` / `F10` | **Desar / Carregar Save State** a la ranura activa |
| `1` – `5` | Seleccionar ranura de Save State (`S1` – `S5`) |
| `F1` – `F4` | Canviar paleta (DMG Verd, Pocket, LCD BGB, Blanc i Negre) |
| `F5` | Activar / desactivar **LCD Ghosting** (anti-parpelleig 30 Hz) |
| `F6` | Activar / desactivar **Escalat enter exacte** (`1×`, `2×`, `3×`, `4×`...) |
| `F7` | Activar / desactivar **VSync (`DwmFlush`)** |
| `F8` | Commutar entre **píxels nítids (*Nearest Neighbor*)** i **filtre bilineal** |
| `M` | Silenciar / Activar so |
| `+` / `-` | Pujar / Baixar volum |

---

## Desat de partides (`.sav` vs Save States)

Tots els fitxers de desat es guarden automàticament a la mateixa carpeta i amb el mateix nom base que la ROM:

* **Memòria de bateria (`NomDelJoc.sav`):** gestionada pel propi joc (per exemple, guardar partida a *Zelda* o *Pokémon*). Es carrega automàticament en obrir la ROM i es bolca a disc en calent (~1,5 s després de modificar-se la RAM) i en tancar l'emulador.
* **Save States (`NomDelJoc.st1` – `NomDelJoc.st5`):** instantànies completes de tota la consola en qualsevol segon. Inclouen una comprovació de *hash* FNV-1a perquè no es pugui carregar per error un estat d'una altra ROM.

---

## Menús i diagnòstic

* **Arxiu:** obrir ROM, desar/carregar Save State, triar ranura (`1`–`5`), reiniciar, pausar i sortir.
* **Vídeo:** commutadors de *LCD Ghosting*, *Escalat enter*, *VSync* i *Filtre bilineal*.
* **Àudio:** silenci, volum, activació/desactivació individual dels 4 canals (`CH1`–`CH4`), **Provar so (to 440 Hz)** per validar `winmm.dll` i **Diagnòstic d'àudio** (dispositius, codis d'error, buffers en cua, pic PCM i estat dels registres `NR50`/`NR51`/`NR52`).
* **Paleta:** 4 esquemes de color monocroms de 4 tons.
* **Controls:** commutador de disposició **Comandament estil Nintendo (`B=A, A=B`)** i resum de dreceres.

La barra d'estat mostra en temps real els FPS, la ranura activa (`S1`–`S5`), el volum i l'indicador d'àudio (`[SO]`), i la detecció del comandament (`Pad1`).

---

## Limitacions conegudes

* **Només Game Boy clàssica (DMG):** no implementa les extensions de doble velocitat ni les paletes de color pròpies de Game Boy Color (les ROMs híbrides `.gbc` compatibles enrere sí que funcionen en mode DMG).
* **PPU per *scanline*:** no emula canvis de registres a meitat de línia (*mid-scanline effects*) propis d'algunes demos tècniques.
* **Sense rellotge en temps real (RTC):** els cartutxos MBC3 amb RTC funcionen però retornen un *stub* fix al llegir els registres de rellotge.
* **Sense Cable Link:** el port sèrie no està emulat.

---

## Autoria i avís legal

* **Codi i documentació creats per Gemini** (IA).
* Projecte amb finalitat exclusivament educativa i tècnica. No inclou ni distribueix ROMs ni el *Boot ROM* original de Nintendo. "Game Boy" és una marca registrada de Nintendo Co., Ltd.
