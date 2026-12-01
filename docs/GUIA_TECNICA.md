# Guia Tècnica Pas a Pas: Com funciona l'emulador de Game Boy DMG en PowerShell

Aquest manual desglossa l'arquitectura i el codi font de `GameBoyDMG.ps1` (`GbDmgV5`) perquè puguis entendre, depurar i ampliar cada peça d'un emulador real de consola de 8 bits sense dependències externes.

---

## Índex

1. [Arquitectura híbrida: per què PowerShell + C#](#1-arquitectura-híbrida-per-què-powershell--c)
2. [El cor del sistema: fils i sincronització (`EmulatorRunner`)](#2-el-cor-del-sistema-fils-i-sincronització-emulatorrunner)
3. [El bus de memòria i els cartutxos (MBC i `.sav`)](#3-el-bus-de-memòria-i-els-cartutxos-mbc-i-sav)
4. [La CPU Sharp SM83](#4-la-cpu-sharp-sm83)
5. [Timers i entrada combinada (Teclat + XInput)](#5-timers-i-entrada-combinada-teclat--xinput)
6. [La PPU i el vídeo sense tremolors (`GbCanvas`)](#6-la-ppu-i-el-vídeo-sense-tremolors-gbcanvas)
7. [L'APU, `waveOut` i el Control Dinàmic de Freqüència](#7-lapu-waveout-i-el-control-dinàmic-de-freqüència)
8. [Save States i integritat de dades](#8-save-states-i-integritat-de-dades)
9. [La capa WinForms en PowerShell](#9-la-capa-winforms-en-powershell)
10. [Idees per experimentar i ampliar el codi](#10-idees-per-experimentar-i-ampliar-el-codi)

---

## 1. Arquitectura híbrida: per què PowerShell + C#

La CPU original de la Game Boy (Sharp SM83) funciona a **4,194304 MHz** (4.194.304 cicles per segon, o ~70.224 cicles per fotograma).

* **Si ho féssim en PowerShell pur:** cada instrucció del script crea objectes .NET i passa per l'intèrpret. El rendiment real es queda en unes desenes de kHz —unes 100 vegades massa lent per a una Game Boy.
* **La solució híbrida (`Add-Type`):** PowerShell corre sobre .NET. Quan executem `Add-Type -TypeDefinition $csharpCode`, el compilador compila en memòria el codi C# a codi màquina (JIT) en menys d'un segon. Així mantenim **un únic fitxer `.ps1` portable**, però el nucli d'emulació corre a velocitat nativa de .NET.

### Repartiment de responsabilitats

```mermaid
flowchart LR
    subgraph PS["Capa PowerShell (Fil UI / WinForms)"]
        UI[Finestra, Menús i Barra d'estat]
        IO[Drag & Drop, .gb, .sav i .st1-.st5]
        KB[Events KeyDown / KeyUp]
        UIT[uiTimer 500 ms: FPS i Auto-desat]
    end

    subgraph CS["Nucli C# compilat amb Add-Type (GbDmgV5)"]
        RUN[EmulatorRunner - Fil dedicat]
        PAD[XInputReader]
        EMU[Emulator: CPU + Bus + Timers + PPU]
        APU[Apu: 4 Canals + Filtre]
        WAV[WaveOutPlayer - winmm.dll]
        CAN[GbCanvas - Bitmap Pinned]
    end

    KB -->|SetKey| EMU
    PAD -->|Poll| RUN
    RUN -->|RunFrame| EMU
    EMU -->|Step| APU
    APU -->|PushSample| WAV
    RUN -->|BeginInvoke| CAN
    CAN -->|CopyDisplayBuffer| EMU
    UIT -->|ConsumeDirtySaveRam| EMU
    IO -->|LoadRom / SaveState| EMU
```

---

## 2. El cor del sistema: fils i sincronització (`EmulatorRunner`)

Un dels errors més habituals en crear un emulador amb WinForms és fer servir un `System.Windows.Forms.Timer` per executar els fotogrames. A Windows, el temporitzador `WM_TIMER` té una resolució aproximada de **15,6 ms** i baixa prioritat: provoca pauses irregulars (*judder*) i bloqueja la interfície si el fotograma triga una mica més.

### Com ho resol `EmulatorRunner`

1. **Fil dedicat (`ThreadPriority.AboveNormal`):** l'emulació viu en un fil en segon pla independent del fil de la finestra. La finestra respon instantàniament als menús i al redimensionament.
2. **Rellotge d'alta resolució:** en iniciar l'script cridem `timeBeginPeriod(1)` de `winmm.dll` perquè `Thread.Sleep(1)` tingui granularitat d'1 ms en lloc de 15,6 ms, i mesurem el temps amb `System.Diagnostics.Stopwatch`.
3. **VSync amb `DwmFlush()`:** en lloc d'esperar a cegues, el bucle espera al refresc del compositor d'escriptori de Windows (*Desktop Window Manager*). Com que controla `nextFrameMs += 1000.0 / 59.7275`, funciona igual de bé en monitors de **60 Hz, 120 Hz o 144 Hz** sense accelerar el joc.
4. **Repintat sense col·lapse (`Interlocked.Exchange`):** per dibuixar sobre WinForms des d'un altre fil cal cridar `canvas.BeginInvoke(DoPaint)`. Si el fil de la UI estigués ocupat (per exemple, arrossegant la finestra), la variable atòmica `paintPending` evita que s'acumulin centenars de peticions de dibuix pendents:

```csharp
private void RequestRepaint()
{
    // Només encola un repintat si no n'hi ha cap pendent
    if (Interlocked.Exchange(ref paintPending, 1) == 0)
    {
        canvas.BeginInvoke((Action)DoPaint);
    }
}
```

5. **Seguretat entre fils (`lock`):** hi ha tres cadenats separats per evitar bloquejos innecessaris:
   * `emuLock`: protegeix l'estat de la CPU/memòria quan PowerShell carrega una ROM o fa un Save State.
   * `frameLock`: protegeix únicament la còpia del `frontBuffer` cap a la pantalla.
   * `keyLock`: protegeix l'estat dels botons entre el fil UI (teclat) i el fil d'emulació (XInput i CPU).

---

## 3. El bus de memòria i els cartutxos (MBC i `.sav`)

La CPU Sharp SM83 només té un bus d'adreces de **16 bits**, cosa que vol dir que només pot veure **65.536 posicions (`0x0000` – `0xFFFF`)** alhora. Tot el maquinari (ROM, pantalla, àudio, comandament i RAM) es controla llegint i escrivint adreces d'aquest mapa.

### Mapa de memòria (`ReadByte` / `WriteByte`)

| Rang | Mida | Component | Funció |
| :--- | :--- | :--- | :--- |
| `0x0000` – `0x3FFF` | 16 KB | **ROM Banc 0** | Codi fix del cartutx (vectors d'interrupció i capçalera `0x0100–0x014F`). |
| `0x4000` – `0x7FFF` | 16 KB | **ROM Banc N** | Finestra intercanviable controlada pel xip MBC del cartutx. |
| `0x8000` – `0x9FFF` | 8 KB | **VRAM** | Gràfics (*tiles* i mapes de fons) que llegeix la PPU. |
| `0xA000` – `0xBFFF` | 8 KB | **ERAM** | RAM externa dins del cartutx (sovint alimentada per pila per desar partides). |
| `0xC000` – `0xDFFF` | 8 KB | **WRAM** | Memòria RAM interna de treball de la consola. |
| `0xE000` – `0xFDFF` | ~7,5 KB | **Echo RAM** | Mirall exacte de la WRAM (`addr - 0xE000`). |
| `0xFE00` – `0xFE9F` | 160 B | **OAM** | Taula d'atributs dels 40 *sprites* (4 bytes per sprite). |
| `0xFF00` – `0xFF7F` | 128 B | **Registres I/O** | Joypad (`FF00`), Timers (`FF04–FF07`), APU (`FF10–FF3F`), PPU (`FF40–FF4B`). |
| `0xFF80` – `0xFFFE` | 127 B | **HRAM** | RAM ràpida accessible durant transferències DMA. |
| `0xFFFF` | 1 B | **IE** | *Interrupt Enable*: màscara que indica quines interrupcions estan permeses. |

### Com funcionen els MBC (*Memory Bank Controllers*)

Com que molts jocs ocupen entre 64 KB i 2 MB però l'espai de ROM és de només 32 KB, els cartutxos incorporen un xip controlador (**MBC**). Quan el joc **escriu** en adreces de ROM (`0x0000–0x7FFF`), en realitat no modifica la ROM (és de només lectura), sinó que envia ordres a l'MBC (`WriteMbc`):

* **MBC0 (`ROM ONLY`):** fins a 32 KB plans (*Tetris*, *Dr. Mario*).
* **MBC1:** el més comú. Escriure a `0x2000–0x3FFF` canvia el banc de ROM (el banc 0 es tradueix automàticament a 1); escriure `0x0A` a `0x0000–0x1FFF` habilita la RAM externa.
* **MBC2:** incorpora 512 × 4 bits de RAM interna pròpia. El bit 8 de l'adreça (`addr & 0x0100`) decideix si habilita la RAM o canvia el banc de ROM.
* **MBC3:** adreça fins a 128 bancs de ROM (2 MB) i 4 bancs de RAM (*Pokémon Red/Blue*).
* **MBC5:** suporta bancs de 9 bits (fins a 8 MB) i permet seleccionar el banc 0 a la zona alta.

### Auto-desat en calent dels fitxers `.sav`

Cada cop que un joc amb bateria escriu a `0xA000–0xBFFF`, el bus marca `ramDirty = true` i anota l'instant (`lastRamWriteTick = Environment.TickCount`). Cada 500 ms, el `uiTimer` de PowerShell crida `ConsumeDirtySaveRam(1500)`: si han passat 1,5 segons sense noves escriptures (senyal que el joc ha acabat d'escriure el bloc de partida), es bolca el fitxer `.sav` a disc automàticament. També es força un desat net en tancar la finestra o canviar de ROM.

---

## 4. La CPU Sharp SM83

La SM83 és un híbrid entre l'Intel 8080 i el Zilog Z80.

### Registres i *Flags*

Té 8 registres de 8 bits que es poden combinar en parelles de 16 bits (`AF`, `BC`, `DE`, `HL`), més el punter de pila (`SP`) i el comptador de programa (`PC`).

El registre **`F` (Flags)** guarda el resultat de les operacions aritmètiques als seus 4 bits superiors (els 4 inferiors són sempre `0`):

| Bit | Nom | Significat |
| :---: | :---: | :--- |
| 7 (`0x80`) | **Z (Zero)** | El resultat ha estat 0. |
| 6 (`0x40`) | **N (Subtract)** | L'última operació ha estat una resta (usat per `DAA`). |
| 5 (`0x20`) | **H (Half-Carry)** | Hi ha hagut arrossegament del bit 3 al bit 4 (del nibble baix a l'alt). |
| 4 (`0x10`) | **C (Carry)** | Hi ha hagut desbordament fora dels 8 o 16 bits. |

> **Per què `ResetInternal()` inicialitza `PC = 0x0100`, `A = 0x01`, `F = 0xB0`?**
> En una consola real, la Boot ROM interna de 256 bytes mostra el logotip de Nintendo i deixa tots els registres en aquest estat exacte just abans de saltar a `0x0100`. Inicialitzar-los així ens permet arrencar qualsevol joc sense necessitar el fitxer proprietari de la Boot ROM.

### Cicle *Fetch → Decode → Execute* (`StepCpu`)

Cada crida a `StepCpu()` fa quatre passos i retorna el nombre de **cicles de rellotge** (T-cycles) que ha consumit la instrucció:

1. **Comprova `HALT`:** si la CPU estava aturada esperant una interrupció i hi ha algun bit actiu a `ie & ifReg & 0x1F`, es desperta.
2. **Gestiona interrupcions:** si l'interruptor global `ime` està activat i hi ha una interrupció pendent, prioritza per ordre de bit, desa `PC` a la pila (`Push(PC)`), esborra el bit de `ifReg` i salta al vector corresponent:
   * Bit 0 (`0x0040`): **VBlank** (final de dibuix del fotograma)
   * Bit 1 (`0x0048`): **LCD STAT** (coincidència de línia `LY == LYC` o canvi de mode)
   * Bit 2 (`0x0050`): **Timer** (desbordament de `TIMA`)
   * Bit 3 (`0x0058`): **Serial**
   * Bit 4 (`0x0060`): **Joypad** (botó premut)
3. **Executa l'*opcode* (`ExecOpcode`):**
   * Els blocs regulars `0x40–0x7F` (`LD r, r'`) i `0x80–0xBF` (operacions ALU: `ADD`, `SUB`, `AND`, `XOR`, `OR`, `CP`) es descodifiquen amb operacions de bits sobre l'*opcode*, estalviant més de 120 `case` repetitius.
   * Si l'*opcode* és `0xCB`, llegeix un segon byte i crida `ExecCb()` per a rotacions, desplaçaments i operacions de bit (`BIT`, `RES`, `SET`).
4. **Retard d'`EI`:** a la Game Boy real, la instrucció `EI` (`0xFB`) no activa les interrupcions fins *després* de la instrucció següent. Per això fem servir la bandera `eiPending`.

---

## 5. Timers i entrada combinada (Teclat + XInput)

### Timers (`UpdateTimers`)

* **`DIV` (`0xFF04`):** comptador intern de 16 bits (`divCounter`) que augmenta a cada cicle de CPU; el registre exposa el byte alt (incrementa a 16.384 Hz). Escriure qualsevol valor a `0xFF04` el posa a zero.
* **`TIMA` (`0xFF05`):** temporitzador programable controlat per `TAC` (`0xFF07`), que selecciona la freqüència entre 4 divisors (`1024`, `16`, `64` o `256` cicles). Quan passa de `0xFF` a `0x00`, es recarrega amb `TMA` (`0xFF06`) i dispara la interrupció de Timer (bit 2 de `ifReg`).

### Joypad actiu a nivell baix + XInput

A la Game Boy, els botons funcionen en **lògica activa a nivell baix**: `1` vol dir **lliure** i `0` vol dir **premut**. El joc escriu a `0xFF00` per seleccionar si vol llegir la creueta (`bit 4 = 0`) o els botons d'acció (`bit 5 = 0`), i després llegeix els 4 bits baixos.

Perquè **teclat i comandament convisquin sense anul·lar-se**, mantenim màscares separades (`kbDir`/`kbBtn` i `padDir`/`padBtn`) i les combinem amb una operació AND binària (`&`):

```csharp
// Com que 0 = premut, l'AND fa que si qualsevol dels dos prem un botó, el bit sigui 0
byte combDir = (byte)(kbDir & padDir);
byte combBtn = (byte)(kbBtn & padBtn);

// Flanc descendent (abans era 1, ara és 0) -> dispara interrupció Joypad
if (((lastCombinedDir & ~combDir) != 0) || ((lastCombinedBtn & ~combBtn) != 0))
{
    pendingJoyIrq = true;
}
```

La classe `XInputReader` comprova al constructor quina DLL d'XInput hi ha disponible al sistema (`xinput1_4.dll` → `xinput1_3.dll` → `xinput9_1_0.dll`). Si no detecta cap comandament connectat, activa un temporitzador `rescanCountdown = 60` per escanejar els 4 slots només un cop per segon i no malgastar CPU.

---

## 6. La PPU i el vídeo sense tremolors (`GbCanvas`)

La PPU (*Picture Processing Unit*) dibuixa **144 línies visibles** de 160 píxels i després passa **10 línies invisibles de VBlank** (total: 154 línies × 456 cicles = **70.224 cicles per fotograma**).

### Màquina d'estats d'una línia (456 cicles)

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

### Com es pinta cada línia (`RenderScanline`)

Les imatges no es guarden píxel a píxel, sinó en **rajoles (*tiles*) de 8×8 píxels** on cada fila ocupa **2 bytes** (2 bits per píxel = 4 tons de gris). El color d'un píxel s'obté combinant el bit corresponent del byte alt i el del byte baix, i passant l'índex `0..3` per la paleta (`BGP`, `OBP0` o `OBP1`).

Cada línia es compon en 3 capes:
1. **Background:** mapa de 32×32 *tiles* amb desplaçament cíclic (`SCX`, `SCY`).
2. **Window:** capa fixa superposada a partir de (`WX - 7`, `WY`), habitual per a marcadors i quadres de text. Fa servir el comptador intern `winLine`, que només avança quan la finestra realment es dibuixa a la línia.
3. **Sprites (OBJ):** selecciona fins a **10 sprites** de la taula OAM que creuin la línia `LY`, els ordena per coordenada X ascendent (prioritat DMG) i dibuixa els píxels no transparents (`colIdx != 0`), respectant el bit de prioritat darrere del fons (`behindBg`).

### Els 4 trucs clau per eliminar tremolors i *tearing*

1. **Doble *buffer* sincronitzat a VBlank (`RunFrame`):** la PPU pinta sempre a `backBuffer` i només copia a `frontBuffer` en completar `LY == 144`. Si un joc apaga l'LCD breument per carregar gràfics, `lcdOffFrames` espera 3 fotogrames abans de netejar la pantalla per evitar flaixos blancs.
2. **Memòria *pinned* a `GbCanvas`:** fixem l'array `Pixels` en memòria amb `GCHandle.Alloc(Pixels, GCHandleType.Pinned)` i creem un `Bitmap` que hi apunta directament. Això elimina el cost de `Bitmap.LockBits()` i `Marshal.Copy()` en cada fotograma. A més, `ControlStyles.Opaque` impedeix que Windows esborri el fons abans de pintar.
3. **Escalat enter exacte (`IntegerScale`):** garanteix que cada píxel de la Game Boy ocupi exactament `N × N` píxels reals del monitor, eliminant el shimmer/tremolor d'scroll.
4. **LCD Ghosting sense sobrecàrrega (`CopyDisplayBuffer`):** molts jocs alternen sprites a 30 Hz. La fusió 50/50 amb el fotograma anterior es fa amb una sola operació a nivell de bits per píxel, sense descompondre els canals R, G i B:

```csharp
// Mitjana exacta (a + b) / 2 per als 3 canals RGB simultàniament sense overflow entre bytes
int avg = (((a ^ b) & 0x00FEFEFE) >> 1) + (a & b & 0x00FFFFFF);
```

---

## 7. L'APU, `waveOut` i el Control Dinàmic de Freqüència

### Els 4 canals i el *Frame Sequencer* (`Apu`)

L'APU genera so matemàticament cicle a cicle i el coordina amb un **Frame Sequencer a 512 Hz** (cada 8.192 cicles):

| Canal | Tipus d'ona | Característiques clau |
| :--- | :--- | :--- |
| **CH1** | Quadrada + *Sweep* | 4 cicles de treball (`DutyTable`), envoltant de volum i escombrat de freqüència (`NR10`). |
| **CH2** | Quadrada | Igual que CH1 però sense escombrat de freqüència. |
| **CH3** | *Wave RAM* | Llegeix cíclicament 32 mostres de 4 bits emmagatzemades a `0xFF30–0xFF3F`. |
| **CH4** | Soroll (*Noise*) | Registre de desplaçament amb realimentació lineal (**LFSR**) de 15 o 7 bits per percussió. |

### De 4,19 MHz a 44.100 Hz sense clics ni *aliasing*

* **Mostreig *Boxcar*:** cada mostra de sortida equival a ~95,11 cicles de CPU (`4194304 / 44100`). En lloc de prendre una única lectura instantània (que genera soroll metàl·lic), acumulem totes les lectures dins d'aquesta finestra (`mixSumL`, `mixSumR`) i n'extraiem la mitjana.
* **Filtre passa-alts d'1 pol:** els DAC de la Game Boy deixen un offset de corrent continu (*DC offset*) quan un canal s'encén o s'apaga, produint clics secs. Aquest filtre el suavitza en 2 línies:

```csharp
float outL = inL - hpfCapL;
hpfCapL = inL - outL * 0.996f;
```

### Sortida nativa `waveOut` (`WaveOutPlayer`)

Per no dependre de cap llibreria externa (com NAudio o SDL2), fem P/Invoke directe sobre `winmm.dll`.
* Reservem **6 buffers circulars** de 512 mostres estèreo (~11,6 ms cadascun) amb memòria fixada (`GCHandleType.Pinned`) i capçaleres `WAVEHDR` preparades un sol cop a l'inici.
* Fem servir **`CALLBACK_NULL`** i inspeccionem el bit `WHDR_DONE` (`0x01`) del camp `dwFlags` per reciclar els buffers acabats. Això evita problemes de compatibilitat amb handles d'esdeveniments a diversos controladors d'àudio de Windows 11.

### Control Dinàmic de Freqüència (DRC)

La Game Boy corre a **59,7275 Hz**, però un monitor típic va a **60,00 Hz**. Si ens limitem a seguir el VSync del monitor, generarem un ~0,45% massa de mostres d'àudio cada segon fins omplir els buffers i causar talls.

El bucle de `EmulatorRunner` mesura quants buffers hi ha en cua (`q = audio.GetQueuedCount()`) i ajusta suaument els cicles per mostra en un **±1,5%** al voltant de l'objectiu de 2,5 buffers:

```csharp
int q = audio.GetQueuedCount();
double skew = 1.0 + Math.Max(-0.015, Math.Min(0.015, (q - 2.5) * 0.0045));
emu.Audio.SetRateSkew(skew);
```

Aquesta microvariació és imperceptible per a l'oïda humana i manté el vídeo clavats al VSync i l'àudio continu sense espetecs.

---

## 8. Save States i integritat de dades

A diferència d'un `.sav` (que només desa la memòria externa del cartutx quan el joc ho decideix), un **Save State** (`.st1` – `.st5`) congela l'estat complet del maquinari en un instant qualsevol mitjançant `BinaryWriter` i `BinaryReader`.

### Estructura binària d'un fitxer `.st*`

| Camp | Mida | Contingut |
| :--- | :--- | :--- |
| **Magic** | 4 bytes | Cadena ASCII `"GBST"` per identificar el format. |
| **Versió** | `int32` | Versió d'esquema (`1`) per rebutjar fitxers incompatibles en el futur. |
| **ROM Hash** | `uint32` | Hash **FNV-1a** de la ROM carregada; impedeix carregar l'estat d'un altre joc. |
| **CPU** | 15 bytes | `A, F, B, C, D, E, H, L`, `SP`, `PC`, `ime`, `eiPending`, `halted`. |
| **Memòria** | Variable | `VRAM` (8 KB), mida + `ERAM`, `WRAM` (8 KB), `OAM`, `HRAM`, `IO`, `IE`, `IF`. |
| **MBC i Timers** | ~37 bytes | Bancs actius, mode MBC, `divCounter`, `timaCounter`, `TIMA`, `TMA`, `TAC`, `joySelect`. |
| **PPU + Imatge** | ~92 KB | Registres LCD + còpia directa del `frontBuffer` (160×144 `int32`) per refresc instantani. |
| **APU** | ~240 bytes | Tots els registres, *Wave RAM*, comptadors de fase, LFSR i envoltants dels 4 canals. |

---

## 9. La capa WinForms en PowerShell

Un cop compilat el bloc C#, la resta del fitxer `.ps1` és una capa de coordinació lleugera i fàcil de mantenir:

* **High-DPI:** crida `[GbDmgV5.NativeMethods]::SetProcessDPIAware()` abans de crear cap control perquè Windows no reescali borrosament la finestra ni els textos.
* **Mida inicial exacta (`Add_Shown`):** calcula la mida client sumant l'alçada real del menú i la barra d'estat amb el DPI actual (`576 + $menuStrip.Height +$statusStrip.Height`) perquè la pantalla arrenqui exactament a **4× (640×576)**.
* **Paletes en RGB de 24 bits (`0xE0F8D0`):** a PowerShell, un literal de 32 bits que comença per `0xFF...` s'avalua com un `Int32` negatiu i falla en fer un *cast* a `[uint32]`. Passant valors positius de 24 bits i aplicant el canal alfa `0xFF000000` dins de C#, evitem qualsevol error tant a PowerShell 5.1 com a PowerShell 7+.
* **Interceptar `F10`:** a Windows, `F10` activa per defecte la barra de menús. Marcar `$e.Handled =$true` i `$e.SuppressKeyPress =$true` a `Add_KeyDown` permet utilitzar `F10` netament per carregar Save States.
* **Tancament net (`Add_FormClosing` / `Add_FormClosed`):** atura primer el `uiTimer`, després el fil `EmulatorRunner`, desa la bateria `.sav`, allibera la memòria *pinned* d'àudio (`waveOutClose`) i vídeo (`GCHandle.Free`) i restaura el rellotge del sistema amb `timeEndPeriod(1)`.

---

## 10. Idees per experimentar i ampliar el codi

Si vols posar a prova el que has après tocant el codi directament, aquí tens 4 reptes ordenats de menor a major dificultat:

1. **Afegir un visor de VRAM / Tiles:** crear una finestra WinForms secundària que llegeixi `vram` (`0x8000–0x97FF`) i dibuixi els 384 *tiles* en un `Bitmap` de 128×192 píxels en temps real.
2. **Suport de paletes personalitzades per fitxer JSON:** guardar configuracions de color, volum i darrera carpeta de ROMs en un `config.json` al costat del script.
3. **Passar els tests de precisió de Blargg:** provar la ROM gratuïta `cpu_instrs.gb` de Blargg (llegint la sortida pel port sèrie `0xFF01`/`0xFF02`) per verificar cada instrucció de la CPU.
4. **Mode Game Boy Color (CGB):** duplicar `VRAM` (2 bancs) i `WRAM` (8 bancs), afegir les paletes RGB de 15 bits (`BCPS`/`BCPD`, `OCPS`/`OCPD`) i el mode de doble velocitat de CPU (`KEY1` a `0xFF4D`).
