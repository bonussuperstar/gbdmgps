# Postmortem Tècnic — Evolució i Arquitectura de GbCgbV9Dev

Anàlisi retrospectiva de les decisions d'arquitectura, colls d'ampolla de rendiment, errors d'integració resolts i lliçons d'enginyeria extretes durant el desenvolupament de **GbCgbV9Dev** (emulador de **Nintendo Game Boy DMG** i **Game Boy Color CGB**).

Documenta el pas d'un prototip monolític en PowerShell cap a una arquitectura híbrida amb nucli compilat en **C#**, telemetria d'àudio desacoblada per ***Named Pipes*** (protocol `GBMV`) per a visualitzadors externs **Direct3D 9**, i càrrega nativa en memòria de cartutxos comprimits en **`.zip`**.

---

## 1. Resum Executiu del Redisseny

Les primeres iteracions de l'emulador (`v1`–`v7`) concentraven la CPU, la PPU, l'APU i tots els formularis WinForms dins d'un únic fitxer `.ps1`. Quan es va abordar la compatibilitat completa amb **Game Boy Color (CGB)** —mode de doble velocitat a 8,38 MHz, doble banc de VRAM, transferències HDMA i paletes RGB555 per píxel— van aparèixer tres límits estructurals:

1. **Saturació del temps de fotograma (16,74 ms):** La interpretació d'instruccions SM83 i la composició per línia d'escombrat (*scanline*) en PowerShell pur superaven sovint el pressupost de temps per fotograma, provocant caigudes per sota dels 60 FPS i talls en el flux d'àudio.
2. **Contenció del fil d'interfície (UI Thread):** Dibuixar visualitzacions musicals complexes dins del mateix fil GDI+ de WinForms competia directament amb el temporitzador d'emulació i la resposta del teclat.
3. **Manteniment d'un fitxer monolític de milers de línies:** Qualsevol canvi en un inspector de depuració (VRAM, OAM, CPU o oscil·loscopi) obligava a navegar per un únic espai de noms global amb risc d'efectes col·laterals.

La versió **v9-Dev** va resoldre aquests tres eixos mitjançant una separació estricta per capes: nucli crític en C# (`core\*.cs`), interfície i depuració modular en PowerShell (`ui\*.ps1`), visualitzadors externs accelerats per GPU (`visualizers\*.ps1`) comunicats per *Named Pipe*, i càrrega transparent de fitxers `.zip` en memòria.

---

## 2. Partició Híbrida: Nucli en C# (`core\`) vs. Interfície en PowerShell (`ui\`)

### 2.1 Problemes trobats en l'execució pura en PowerShell

* **Cost per instrucció en bucles tancats:** Cada lectura de memòria, decodificació d'opcode SM83 o actualització de registres de la PPU implicava avaluar expressions del motor de PowerShell i convertir tipus dinàmics (`PSObject`). En mode CGB a doble velocitat (**140.448 cicles T per fotograma**), el temps de còmput superava els 20–25 ms per fotograma.
* **Transferència de píxels a GDI+:** Actualitzar 23.040 píxels (160×144) mitjançant crides gestionades des d'un bucle de PowerShell introduïa una latència de renderitzat inacceptable en escalar la finestra a 3× o 4×.
* **Pressió sobre el recol·lector de brossa (GC):** La creació recurrent d'arrays o objectes temporals dins del bucle d'àudio (44.100 mostres/segon) generava pauses esporàdiques del GC perceptibles com a espetecs (*clicks*) al so.

### 2.2 Solució implementada

* **Compilació al vol amb `Add-Type`:** Tota la lògica d'emulació es va reescriure en classes de C# dins de `core\*.cs` (CPU SM83, PPU DMG/CGB, APU, controladors MBC1/MBC3/MBC5, `GbCanvas` i `EmulatorRunner`). A l'arrencada, `GameBoyCGB_Dev.ps1` compila aquest bloc en memòria en menys d'un segon i executa el bucle d'emulació com a codi IL natiu optimitzat pel JIT de .NET.
* **Memòria plana preassignada:** Els bancs de ROM, WRAM (32 KB en CGB), VRAM (16 KB en 2 bancs), OAM (160 bytes) i el *framebuffer* (`int[]` ARGB32) s'assignen un sol cop en carregar el cartutx, reduint gairebé a zero les assignacions de memòria durant el joc.
* **Modularització seqüencial de la UI (`ui\01` a `ui\10`):** La capa de PowerShell es va dividir en 10 fitxers amb responsabilitats aïllades (configuració, càrrega de ROMs/desats, inspectors de VRAM, OAM, CPU, oscil·loscopi i formulari principal). Això permet editar finestres de depuració o dreceres de teclat sense recompilar cap DLL externa.

### 2.3 Impacte mesurat

| Mètrica | Implementació monolítica (PowerShell) | Arquitectura híbrida (C# + PowerShell) |
| :--- | :--- | :--- |
| **Temps de còmput per fotograma (CGB 8,38 MHz)** | ~18–26 ms (inestable a 60 FPS) | ~1,2–2,5 ms (marge >14 ms per fotograma) |
| **Estabilitat del búfer d'àudio (44,1 kHz)** | Micro-talls en obrir inspectors `Dev` | Flux continu sense interrupcions |
| **Temps d'iteració en canvis d'interfície** | Calia revisar tot el fitxer monolític | Edició aïllada al mòdul `ui\XX-*.ps1` |

---

## 3. Telemetria Musical per *Named Pipes* (`GBMV` v1) i Visualitzadors D3D9

### 3.1 El repte de visualitzar l'àudio sense frenar l'emulador

L'objectiu era oferir visualitzadors musicals reactius als 4 canals del xip de so de la Game Boy (com el **Mandala** o el **Túnel 3D**), però renderitzar geometria 3D o centenars de primitives GDI+ dins del procés principal bloquejava el fil d'interfície WinForms.

La solució va ser tractar l'APU com un **productor de telemetria** i delegar el renderitzat a **processos externs independents** (`visualizers\*.ps1`) accelerats per maquinari amb **Direct3D 9**, comunicats a través d'un *Named Pipe* local de Windows (`\\.\pipe\GbCgbV9Dev_MusicVis`).

### 3.2 Errors i colls d'ampolla resolts en el disseny del *Pipe*

1. **Bloqueig en espera de connexió (`WaitForConnection`):**
   * *Error inicial:* Si el servidor del *pipe* esperava de manera síncrona l'arribada d'un client, l'emulador quedava congelat fins que s'obria un visualitzador.
   * *Correcció:* `core\ApuMusicPipe.cs` es va implementar amb E/S estrictament asíncrona (`PipeOptions.Asynchronous` i `BeginWaitForConnection`). Si no hi ha cap visualitzador connectat, cada fotograma comprova `IsConnected` en nanosegons i descarta el paquet sense consumir CPU.
2. **Desconnexions abruptes del client (`Broken Pipe`):**
   * *Error inicial:* En tancar la finestra d'un visualitzador amb la creu o amb `Ctrl+C`, la següent escriptura des del nucli C# llançava una `IOException` no controlada que interrompia el bucle de `EmulatorRunner`.
   * *Correcció:* El bloc d'escriptura captura l'excepció de desconnexió, tanca netament la instància del flux actual i reobre immediatament l'escolta asíncrona perquè un nou visualitzador s'hi pugui tornar a connectar a l'instant.
3. **Desalineació d'offsets binaris en la trama de 128 bytes:**
   * *Error inicial:* Durant les primeres proves entre el servidor C# i els clients PowerShell, les lectures dels canals 3 i 4 llegien bytes desplaçats perquè els camps d'alineació (*padding*) entre blocs de canal no coincidien amb la mida esperada de 16 bytes per canal.
   * *Correcció:* Es va fixar un contracte binari estricte de **128 bytes** (`GBMV` versió 1) amb blocs alineats a 16 bytes: capçalera (`0x00–0x0F`), Canal 1 (`0x10–0x1F`), Canal 2 (`0x20–0x2F`), Canal 3 (`0x30–0x3F`), còpia íntegra dels 16 bytes de la `Wave RAM` (`0x40–0x4F`), Canal 4 (`0x50–0x5F`) i 32 bytes reservats (`0x60–0x7F`).
4. **Càlcul de freqüència del Canal 4 (Soroll LFSR):**
   * *Error inicial:* A diferència dels canals 1, 2 i 3 —que fan servir un període lineal d'11 bits—, el canal de soroll utilitza un divisor de 3 bits ($r$) i un desplaçament de freqüència de rellotge de 4 bits ($s$) al registre `NR43`. Inicialment s'enviava el byte brut de `NR43`, obligant cada visualitzador a recalcular la freqüència.
   * *Correcció:* El servidor C# calcula directament la freqüència real en Hz ($f = 524288 / (r \cdot 2^{s+1})$) i exposa el bit de mode estret (LFSR de 7 bits vs. 15 bits), simplificant la lògica dels plugins visuals.

---

## 4. Lectura Nativa de ROMs `.zip` en Memòria i Persistència Externa

### 4.1 Per què es va descartar l'extracció a carpetes temporals

Una aproximació habitual en emuladors basats en scripts consisteix a descomprimir el `.zip` a `%TEMP%` i carregar el fitxer `.gb`/`.gbc` resultant. En aquest projecte aquesta estratègia generava tres problemes greus:

* **Pèrdua de partides desades (`.sav`):** Com que el nucli rebia una ruta dins de `%TEMP%`, els fitxers `.sav` (i els 48 bytes de rellotge RTC en cartutxos MBC3) es desaven en una carpeta temporal oculta en lloc de quedar al costat del joc a la carpeta de ROMs de l'usuari.
* **Desconnexió de símbols (`.sym`) i trucs (`.cht`):** El desensamblador de CPU buscava `Joc.sym` a `%TEMP%` i no el trobava mai encara que l'usuari el tingués al costat del `.zip`.
* **Residus i bloquejos de fitxers:** Tancaments inesperats deixaven còpies descomprimides al disc o provocaven errors d'accés si el mateix `.zip` es tornava a obrir.

### 4.2 Disseny final (`Get-RomBytes` a `ui\02-RomAndSaves.ps1`)

* **Descompressió 100% en RAM:** `Get-RomBytes` inspecciona l'arxiu mitjançant `System.IO.Compression.ZipFile`, localitza la primera entrada amb extensió `.gb`, `.gbc` o `.sgb` i mida superior a zero, i la bolca a un `System.IO.MemoryStream` per lliurar l'array `byte[]` al nucli C#. Els recursos `Stream` i `ZipArchive` s'alliberen immediatament en blocs `finally`, sense escriure ni un sol byte temporal al disc.
* **Identitat del cartutx ancorada al `.zip`:** La ruta registrada a l'estat de sessió i a l'historial de *ROMs recents* continua essent la del fitxer `.zip` original. D'aquesta manera, `Get-SavePath`, `Load-Symbols` i `Load-Cheats` resolen automàticament `Joc.sav`, `Joc.sym` i `Joc.cht` al mateix directori que el `.zip`.
* **Unificació d'entrada:** Tant el selector de fitxers (**Arxiu → Obrir ROM**) com l'esdeveniment `Add_DragDrop` de la finestra principal passen pel mateix flux `Load-GbRom` → `Get-RomBytes`, garantint un comportament idèntic independentment de com s'obri el joc.

---

## 5. Lliçons Apreses

1. **Separar el camí crític del camí d'interfície:** Combinar C# per al bucle de cicles i PowerShell per a WinForms ofereix el millor equilibri entre rendiment natiu i rapidesa per construir eines de depuració a mida.
2. **Aïllar la GPU en processos independents:** Utilitzar *Named Pipes* amb trames binàries fixes permet que visualitzadors Direct3D 9 treballin a 60 FPS sense competir pel fil principal ni risc d'inestabilitzar l'emulador.
3. **Contractes binaris explícits i alineats:** Documentar cada byte i offset del protocol `GBMV` evita errors subtils d'interpretació entre el nucli en C# i els scripts clients en PowerShell.
4. **Dissociar l'origen físic dels bytes de la ruta lògica del cartutx:** Extreure la ROM en memòria RAM mentre es conserva la ruta del `.zip` per als fitxers auxiliars manté el directori de ROMs net i preserva totes les funcions de desenvolupament (`.sym`, `.cht`, `.sav`).

---

## 6. Línies de Millora Futures

* **Difusió multiclient al *Named Pipe*:** Ampliar `core\ApuMusicPipe.cs` per mantenir una llista de connexions actives de manera que es puguin tenir oberts simultàniament el visualitzador **Mandala**, el **Túnel 3D** i l'oscil·loscopi extern.
* **Aprofitament dels 32 bytes reservats de `GBMV`:** Exposar a l'offset `0x60–0x7F` el nivell RMS esquerre/dret post-mescla i detectors d'atac (*onset detection*) per canal per facilitar visualitzacions encara més precises.
* **Precisió a nivell de cicle M en conflictes de bus PPU/OAM:** Refinar el bloqueig d'accés a VRAM/OAM durant el Mode 3 de la PPU per millorar la compatibilitat amb demos tècniques i efectes *raster* avançats de Game Boy Color.

---

*Postmortem tècnic redactat amb el suport de Gemini.*