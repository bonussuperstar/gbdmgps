# Guia Tècnica i d'Arquitectura — GbCgbV9Dev

Documentació tècnica de referència de l'emulador **Nintendo Game Boy (DMG)** i **Game Boy Color (CGB)** escrit en **C#** i **PowerShell**. Detalla el disseny híbrid del nucli d'emulació, la comunicació entre processos mitjançant *Named Pipes* (protocol binari `GBMV`), l'arquitectura dels visualitzadors externs accelerats per **Direct3D 9** i el sistema de càrrega de cartutxos comprimits en `.zip` amb persistència externa.

---

## 1. Arquitectura Híbrida: Nucli Compilat en C# i Capa Modular en PowerShell

L'emulació precisa d'una Game Boy Color exigeix sincronitzar la CPU SM83, la PPU per línia d'escombrat (*scanline*), el sintetitzador d'àudio de 4 canals (APU) i els controladors de bancs de memòria (MBC) dins d'una finestra temporal estricta de **16,74 ms per fotograma** (~59,7275 Hz).

### 1.1 Per què dividir el projecte entre C# (`core\`) i PowerShell (`ui\`)?

* **Velocitat d'execució de codi IL natiu:** En mode normal (DMG), la CPU opera a **4,194304 MHz** (70.224 cicles T per fotograma); en mode de doble velocitat CGB (`KEY1`, registre `0xFF4D`), puja a **8,388608 MHz** (140.448 cicles T per fotograma). Executar aquest bucle en PowerShell pur implicaria una sobrecàrrega d'interpretació de l'AST per cada instrucció. En compilar `core\*.cs` al vol mitjançant `Add-Type`, el compilador de C# genera codi IL optimitzat pel JIT de .NET que completa un fotograma sencer en menys de **2 ms**.
* **Gestió de memòria sense assignacions per fotograma:** El nucli treballa directament sobre matrius planes d'enters i bytes (`byte[]` per a ROM/WRAM/VRAM/OAM i `int[]` de 160×144 = 23.040 píxels ARGB32 per al *framebuffer*), evitant la creació d'objectes gestionats dins del bucle crític.
* **Desenvolupament àgil de les eines `Dev`:** Tota la interfície WinForms, els diàlegs de fitxers i els inspectors de maquinari (`ui\01-Config.ps1` a `ui\10-MainForm.ps1`) es mantenen en PowerShell modular, permetent modificar formularis, dreceres o visualitzacions de memòria sense recompilar cap llibreria externa.

### 1.2 Mapa de responsabilitats per capa

| Capa / Fitxer | Tecnologia | Funció tècnica |
| :--- | :--- | :--- |
| `GameBoyCGB_Dev.ps1` | PowerShell | Punt d'entrada. Llegeix i compila `core\*.cs` en memòria amb `Add-Type`, carrega en ordre els mòduls `ui\*.ps1` i arrenca el bucle principal. |
| `core\` (CPU / MMU) | C# (.NET) | Decodificació completa del joc d'instruccions SM83 (incloent-hi prefix `0xCB`), gestió d'interrupcions (`IE`/`IF`), temporitzadors (`DIV`, `TIMA`, `TMA`, `TAC`), DMA OAM i HDMA/GDMA de CGB. |
| `core\` (PPU) | C# (.NET) | Renderitzat línia a línia (Modes 0, 1, 2 i 3), 2 bancs de VRAM CGB (`VBK`), paletes RGB555 (`BCPS`/`BCPD`, `OCPS`/`OCPD`), prioritat de *sprites* i finestra (*Window*). |
| `core\` (APU) | C# (.NET) | Síntesi estèreo a **44.100 Hz** dels 4 canals de so (Pols 1 amb *sweep*, Pols 2, Ona programable amb *Wave RAM* i Soroll LFSR) i control de volum mestre. |
| `core\` (MBC) | C# (.NET) | Paginació de ROM i SRAM per a cartutxos **ROM-Only**, **MBC1**, **MBC3** (amb rellotge en temps real RTC de 5 registres) i **MBC5** (fins a 8 MB de ROM). |
| `core\ApuMusicPipe.cs` | C# (.NET) | Servidor de *Named Pipe* asíncron (`\\.\pipe\GbCgbV9Dev_MusicVis`) que emet trames binàries de 128 bytes amb l'estat instantani de l'APU. |
| `ui\01-Config.ps1` | PowerShell | Persistència de configuració, escala de finestra, paletes DMG personalitzades i historial de ROMs recents. |
| `ui\02-RomAndSaves.ps1` | PowerShell | Càrrega de cartutxos (`.gb`, `.gbc`, `.sgb`, `.zip`), extracció en memòria i gestió de fitxers externs (`.sav`, `.sym`, `.cht`). |
| `ui\03` a `ui\08` | PowerShell | Inspectors en temps real de VRAM/Tilemaps, Oscil·loscopi APU, Desensamblador/Depurador CPU i Taula OAM. |
| `ui\10-MainForm.ps1` | PowerShell | Finestra principal, captura de teclat, *Drag & Drop*, control del *pipe* musical i descoberta dinàmica de plugins a `visualizers\`. |
| `visualizers\*.ps1` | PowerShell + D3D9 | Clients externs independents que llegeixen el *pipe* musical i renderitzen gràfics 3D/2D accelerats per Direct3D 9. |

### 1.3 Sincronització Àudio/Vídeo (`EmulatorRunner` i `GbCanvas`)

* **Ritme governat pel rellotge del sistema:** `EmulatorRunner` avança la CPU en blocs de cicles per fotograma i bolca el *framebuffer* resultant sobre `GbCanvas` (un control WinForms amb `DoubleBuffered` i interpolació *Nearest-Neighbor* per conservar els píxels nítids en qualsevol factor d'escala).
* **Acoblament amb el *Named Pipe*:** Un cop completat cada fotograma de vídeo (~60 Hz), `EmulatorRunner` invoca el servidor `ApuMusicPipe` perquè publiqui l'estat actual dels 4 canals de l'APU abans d'iniciar el fotograma següent.

---

## 2. Subsistema d'Àudio i Telemetria per *Named Pipes* (Protocol `GBMV`)

Per evitar que el renderitzat de visualitzacions complexes competeixi amb el fil d'interfície WinForms o introdueixi latència en el mesclador d'àudio, l'emulador exporta la telemetria del xip de so cap a processos externs mitjançant un **Named Pipe local de Windows**.

### 2.1 Arquitectura del servidor (`core\ApuMusicPipe.cs`)

* **Identificador del canal:** `\\.\pipe\GbCgbV9Dev_MusicVis` (obert des de .NET com a `"GbCgbV9Dev_MusicVis"`).
* **Mode d'operació:** `PipeDirection.Out`, `PipeTransmissionMode.Byte`, `PipeOptions.Asynchronous`.
* **Disseny no bloquejant (Zero-Overhead):**
  1. En iniciar-se, el servidor queda en espera asíncrona de connexions (`BeginWaitForConnection`) sense bloquejar el fil d'emulació.
  2. A cada fotograma, si no hi ha cap client connectat (`!IsConnected`), el mètode de publicació retorna immediatament sense serialitzar ni bloquejar cap recurs.
  3. Quan un visualitzador es connecta, el servidor escriu el paquet de **128 bytes** de manera asíncrona. Si el client es tanca bruscament (`IOException` o *pipe* trencat), el servidor tanca el flux actual i torna automàticament a l'estat d'escolta perquè es pugui obrir un altre visualitzador en qualsevol moment sense reiniciar l'emulador.

### 2.2 Especificació binària de la trama `GBMV` v1 (128 bytes)

Tots els camps multibyte s'empaqueten en ordre **Little-Endian**:

| Offset | Mida | Tipus | Camp | Descripció i origen maquinari |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | 4 B | `char[4]` | `Magic` | Signatura fixa `"GBMV"` (`0x47, 0x42, 0x4D, 0x56`) per validar sincronia de trama. |
| `0x04` | 4 B | `uint32` | `Version` | Versió del format de paquet (`1`). |
| `0x08` | 4 B | `uint32` | `FrameCounter` | Comptador incremental de fotogrames emesos des de l'arrencada del nucli. |
| `0x0C` | 1 B | `byte` | `NR50` | Volum mestre esquerre/dret (`0xFF24`). |
| `0x0D` | 1 B | `byte` | `NR51` | Matriu de *panning* estèreo per canal (`0xFF25`). |
| `0x0E` | 1 B | `byte` | `NR52` | Estat general de l'APU i màscara de canals actius (`0xFF26`, bits 0–3). |
| `0x0F` | 1 B | `byte` | `Flags` | Bit 0: mode doble velocitat CGB (`KEY1` bit 7). |
| `0x10` | 4 B | `float` | `Ch1FreqHz` | Freqüència real del Canal 1 (Pols + Sweep) en Hz. |
| `0x14` | 2 B | `uint16` | `Ch1Period` | Valor brut d'11 bits dels registres `NR13`/`NR14` (0–2047). |
| `0x16` | 1 B | `byte` | `Ch1Volume` | Volum instantani de l'envolupant del Canal 1 (0–15). |
| `0x17` | 1 B | `byte` | `Ch1Duty` | Cicle de treball (`NR11` bits 6–7): `0`=12,5%, `1`=25%, `2`=50%, `3`=75%. |
| `0x18` | 1 B | `byte` | `Ch1Active` | `1` si el Canal 1 està encès i amb DAC habilitat; `0` en cas contrari. |
| `0x19` | 1 B | `byte` | `Ch1Trigger` | Pols de dispar (`1` en el fotograma en què s'escriu el bit 7 de `NR14`). |
| `0x1A` | 6 B | `byte[6]` | `Ch1Pad` | Reservat / alineació de 16 bytes per al Canal 1. |
| `0x20` | 4 B | `float` | `Ch2FreqHz` | Freqüència real del Canal 2 (Pols) en Hz. |
| `0x24` | 2 B | `uint16` | `Ch2Period` | Valor brut d'11 bits dels registres `NR23`/`NR24` (0–2047). |
| `0x26` | 1 B | `byte` | `Ch2Volume` | Volum instantani de l'envolupant del Canal 2 (0–15). |
| `0x27` | 1 B | `byte` | `Ch2Duty` | Cicle de treball (`NR21` bits 6–7): `0`–`3`. |
| `0x28` | 1 B | `byte` | `Ch2Active` | `1` si el Canal 2 està actiu; `0` en cas contrari. |
| `0x29` | 1 B | `byte` | `Ch2Trigger` | Pols de dispar (`NR24` bit 7). |
| `0x2A` | 6 B | `byte[6]` | `Ch2Pad` | Reservat / alineació de 16 bytes per al Canal 2. |
| `0x30` | 4 B | `float` | `Ch3FreqHz` | Freqüència real del Canal 3 (Ona programable) en Hz. |
| `0x34` | 2 B | `uint16` | `Ch3Period` | Valor brut d'11 bits dels registres `NR33`/`NR34` (0–2047). |
| `0x36` | 1 B | `byte` | `Ch3Level` | Nivell de sortida (`NR32` bits 5–6): `0`=Mut, `1`=100%, `2`=50%, `3`=25%. |
| `0x37` | 1 B | `byte` | `Ch3Active` | `1` si el Canal 3 està actiu i amb DAC (`NR30` bit 7); `0` en cas contrari. |
| `0x38` | 1 B | `byte` | `Ch3Trigger` | Pols de dispar (`NR34` bit 7). |
| `0x39` | 7 B | `byte[7]` | `Ch3Pad` | Reservat / alineació de 16 bytes per al Canal 3. |
| `0x40` | 16 B | `byte[16]` | `WaveRam` | Còpia exacta dels 16 bytes de la taula d'ona (`0xFF30–0xFF3F`, 32 mostres de 4 bits). |
| `0x50` | 4 B | `float` | `Ch4FreqHz` | Freqüència estimada del rellotge del generador de soroll LFSR en Hz. |
| `0x54` | 1 B | `byte` | `Ch4Volume` | Volum instantani de l'envolupant del Canal 4 (0–15). |
| `0x55` | 1 B | `byte` | `Ch4Narrow` | Amplada del registre de desplaçament (`NR43` bit 3): `0`=15 bits (soroll blanc), `1`=7 bits (to metàl·lic). |
| `0x56` | 1 B | `byte` | `Ch4Active` | `1` si el Canal 4 està actiu; `0` en cas contrari. |
| `0x57` | 1 B | `byte` | `Ch4Trigger` | Pols de dispar (`NR44` bit 7). |
| `0x58` | 8 B | `byte[8]` | `Ch4Pad` | Reservat / alineació de 16 bytes per al Canal 4. |
| `0x60` | 32 B | `byte[32]` | `Reserved` | Espai reservat a zero per a futures extensions del protocol. |

### 2.3 Fórmules de conversió de freqüència utilitzades pel servidor

A partir del període brut $x \in [0, 2047]$ escrit als registres de freqüència del maquinari:

* **Canals 1 i 2 (Ona quadrada):**
  $$f_{\text{pols}} = \frac{131072}{2048 - x}\text{ Hz}$$
* **Canal 3 (Ona programable de 32 mostres):**
  $$f_{\text{ona}} = \frac{65536}{2048 - x}\text{ Hz}$$
* **Canal 4 (Soroll LFSR amb divisor $r$ i desplaçament $s$ de `NR43`):**
  $$f_{\text{soroll}} = \frac{524288}{r \cdot 2^{s+1}}\text{ Hz} \quad (\text{amb } r = 0,5 \text{ quan el codi divisor és } 0)$$

---

## 3. Sistema de Visualitzadors Externs (`visualizers\`) i Direct3D 9

Els visualitzadors musicals viuen com a scripts independents dins de la carpeta `visualizers\`. Aquesta separació aporta tres avantatges clau:

1. **Aïllament de procés i CPU:** Cada visualitzador s'executa en una instància separada de `powershell.exe` amb el seu propi bucle de missatges Win32 i fil de renderitzat. Si un visualitzador renderitza milers de vèrtexs o shaders pesats, l'emulador principal continua estable a 60 FPS.
2. **Acceleració per maquinari amb Direct3D 9:** Els visualitzadors inclosos (com el **Mandala** i el **Túnel 3D**) defineixen en C# en línia les interfícies COM de `d3d9.dll` (`IDirect3D9`, `IDirect3DDevice9`) amb `D3DCREATE_HARDWARE_VERTEXPROCESSING`. Això permet dibuixar primitives 3D amb transformacions de matriu (Món, Vista, Projecció), *alpha blending* i canvis dinàmics de color directament a la GPU.
3. **Descoberta dinàmica de plugins:** En desplegar el menú **Dev → Visualitzadors musicals** (`ui\10-MainForm.ps1`), l'esdeveniment `Add_DropDownOpening` escaneja en temps real tots els fitxers `*.ps1` de `visualizers\`. Pots afegir o modificar un visualitzador mentre l'emulador està obert i llançar-lo a l'instant sense reiniciar.

### 3.1 Mapeig d'àudio a geometria visual

Els visualitzadors transformen els camps de la trama `GBMV` en paràmetres visuals en temps real:

* **Pols 1 i Pols 2 (`Ch1Volume`, `Ch2Volume`, `Ch1FreqHz`, `Ch2FreqHz`):** Modulen el radi, l'escala dels anells o la velocitat d'avanç de la càmera, mentre que la freqüència determina la tonalitat cromàtica (HSV → RGB).
* **Canal 3 (`WaveRam`):** Les 32 mostres de 4 bits (valors `0`–`15`) s'utilitzen directament per deformar el contorn radial d'ones o malles poligonals segons la forma d'ona real que sona al joc.
* **Canal 4 (`Ch4Volume`, `Ch4Trigger`):** Els cops de caixa o platets (*snare* / *hi-hat*) disparen esclats de lluminositat, vibració de càmera (*shake*) o rotacions sobtades.

### 3.2 Plantilla mínima per crear un nou visualitzador

Desa qualsevol script `.ps1` dins de `visualizers\` seguint aquesta estructura bàsica de connexió i lectura de 128 bytes:

```powershell
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", "GbCgbV9Dev_MusicVis", [System.IO.Pipes.PipeDirection]::In)
Write-Host "Connectant a GbCgbV9Dev_MusicVis..."
$pipe.Connect(5000)

$buf = New-Object byte[] 128
try {
    while ($pipe.IsConnected) {
        $read = 0
        while ($read -lt 128) {
            $n = $pipe.Read($buf, $read, 128 - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        if ($read -lt 128) { break }

        # Valida capçalera "GBMV"
        $magic = [System.Text.Encoding]::ASCII.GetString($buf, 0, 4)
        if ($magic -ne "GBMV") { continue }

        $frame   = [BitConverter]::ToUInt32($buf, 8)
        $ch1Freq = [BitConverter]::ToSingle($buf, 16)
        $ch1Vol  = $buf[22]
        $ch2Vol  = $buf[38]
        $ch4Vol  = $buf[84]

        # Aquí s'actualitza l'escena gràfica (Direct3D 9 / GDI+)
        if (($frame % 30) -eq 0) {
            Write-Host ("Frame {0} | CH1: {1:N1} Hz (Vol {2}) | CH2 Vol: {3} | Noise Vol: {4}" -f $frame, $ch1Freq, $ch1Vol, $ch2Vol, $ch4Vol)
        }
    }
}
finally {
    $pipe.Dispose()
}
```

---

## 4. Càrrega de ROMs Comprimides (`.zip`) i Persistència Externa

El gestor de cartutxos (`ui\02-RomAndSaves.ps1`) unifica la càrrega de ROMs descomprimides (`.gb`, `.gbc`, `.sgb`) i arxivades en `.zip` tant des del diàleg **Arxiu → Obrir ROM (.gb/.gbc/.zip)...** com mitjançant arrossegament directe (*Drag & Drop*) sobre la finestra principal.

### 4.1 Flux d'extracció en memòria (`Get-RomBytes`)

1. **Detecció d'extensió:** Quan `Load-GbRom` rep una ruta, `Get-RomBytes` comprova si l'extensió és `.zip` (sense distingir majúscules o minúscules).
2. **Inspecció d'entrades sense disc temporal:** Obre l'arxiu amb `[System.IO.Compression.ZipFile]::OpenRead($Path)` (assemblatge `System.IO.Compression.FileSystem`) i recorre `Entries` cercant la primera entrada amb extensió `.gb`, `.gbc` o `.sgb` i `Length -gt 0`. 3. **Bolcat a `MemoryStream`:** Obre el flux de l'entrada seleccionada, el copia a un `System.IO.MemoryStream` i retorna `$ms.ToArray()` (`byte[]`) al nucli C#. Tots els objectes `Stream` i `ZipArchive` s'alliberen dins de blocs `finally`, sense crear mai cap fitxer temporal ni modificar el `.zip` original.

### 4.2 Inspecció de la capçalera del cartutx (`0x0100–0x014F`)

Un cop obtingut l'array `byte[]` de la ROM, el nucli llegeix la capçalera interna de Nintendo per configurar el maquinari:

* **`0x0134–0x0143` (Títol):** Nom intern del joc en ASCII.
* **`0x0143` (Flag CGB):** `0x80` indica cartutx híbrid compatible amb DMG i CGB; `0xC0` indica cartutx exclusiu de Game Boy Color.
* **`0x0147` (Tipus de cartutx / MBC):** Selecciona el controlador de memòria (`0x00` ROM-Only, `0x01–0x03` MBC1, `0x0F–0x13` MBC3 amb RTC, `0x19–0x1E` MBC5).
* **`0x0148` i `0x0149` (Mida ROM i SRAM):** Calcula el nombre de bancs de ROM de 16 KB i la mida de la memòria RAM de desat (8 KB, 32 KB, 64 KB o 128 KB).

### 4.3 Resolució de fitxers auxiliars al costat del `.zip`

Tot i que la ROM s'extreu en memòria RAM, la variable de sessió del cartutx conserva la ruta original del `.zip` (per exemple, `D:\ROMs\Zelda_DX.zip`). Totes les funcions de persistència i depuració resolen les rutes canviant únicament l'extensió del `.zip`:

| Fitxer extern | Quan es crea / carrega | Contingut tècnic |
| :--- | :--- | :--- |
| `Zelda_DX.sav` | En carregar la ROM, desar partida o tancar l'emulador | Bolcat complet de la SRAM del cartutx. En cartutxos **MBC3** amb rellotge, afegeix al final els **48 bytes** d'estat del RTC (segons, minuts, hores, dies i marca de temps Unix). |
| `Zelda_DX.sym` | Automàticament en carregar la ROM (si existeix) | Taula de símbols en format `BANC:ADREÇA ETIQUETA` (ex. `00:0150 Start`) utilitzada pel desensamblador CPU (`ui\06-Dev-Cpu.ps1`). |
| `Zelda_DX.cht` | Automàticament en carregar la ROM o des de l'editor de trucs | Llista de codis GameShark (`01VVLLHH`) o GameGenie aplicats en temps real a cada fotograma. |

---

## 5. Eines de Depuració Integrades (Menú `Dev`)

Totes les finestres de depuració es construeixen de manera no modal sobre WinForms i s'actualitzen a intervals sincronitzats amb l'emulador:

* **Inspector de VRAM i Tilemaps (`ui\03-Dev-Vram.ps1`):**
  * Permet commutar entre el **Banc 0** (patrons de *tiles* i mapes d'índexs `0x9800`/`0x9C00`) i el **Banc 1** de CGB (atributs de paleta, inversió X/Y i banc de *tile*).
  * Dibuixa en temps real el rectangle del *viewport* (`SCX`, `SCY`, 160×144 px) sobre el mapa de 256×256 px per depurar el *scroll* i les transicions de pantalla.
  * Mostra les 8 paletes de fons (BG) i 8 paletes d'objectes (OBJ) en format RGB555 de 15 bits amb els seus valors hexadecimals.
* **Inspector d'OAM (`ui\08-Dev-Oam.ps1`):**
  * Inspecciona els 160 bytes de la memòria d'atributs d'objectes (`0xFE00–0xFE9F`, 40 *sprites* × 4 bytes).
  * Renderitza cada *sprite* ampliat (en mode 8×8 o 8×16 segons `LCDC` bit 2) i mostra en passar el ratolí la seva posició `(X, Y)`, índex de *tile*, paleta assignada i *flags* d'atributs.
* **Depurador i Desensamblador CPU (`ui\06-Dev-Cpu.ps1`):**
  * Mostra tots els registres de 16 bits (`AF`, `BC`, `DE`, `HL`, `SP`, `PC`), els indicadors d'estat (`Z`, `N`, `H`, `C`), l'estat d'interrupcions (`IME`, `IE`, `IF`) i el mode de velocitat CGB.
  * Permet aturar l'execució (`F5`), avançar instrucció a instrucció (*Step Into*) i visualitzar les etiquetes simbòliques carregades des de `.sym`.
* **Oscil·loscopi APU (`ui\05-Dev-Scope.ps1`):**
  * Representa gràficament les formes d'ona individuals dels 4 canals de so i el senyal estèreo resultant en temps real.

---

*Documentació tècnica redactada amb el suport de Gemini.*