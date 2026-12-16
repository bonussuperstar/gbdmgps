# Postmortem Tècnic — Arquitectura GbCgbV9Dev

Anàlisi de les decisions de disseny, colls d'ampolla resolts i lliçons apreses durant l'evolució de **GbCgbV9Dev** cap a una arquitectura híbrida en **C#** i **PowerShell** amb telemetria d'àudio per *Named Pipes* i suport natiu de cartutxos comprimits en `.zip`.

---

## 1. Context i Motivació del Redisseny

Les primeres iteracions de l'emulador implementaven tant la lògica d'emulació com la interfície d'usuari dins d'un únic fitxer de PowerShell. A mesura que es van incorporar les prestacions de **Game Boy Color (CGB)** —mode de doble velocitat a 8,38 MHz, doble banc de VRAM, transferències HDMA i paletes de color per píxel— el manteniment i el rendiment van evidenciar tres límits clars:

1. **Cost d'interpretació en bucles crítics:** Executar milions de cicles de CPU SM83 i composicions per *scanline* de la PPU en PowerShell pur penalitzava l'estabilitat dels 60 FPS en escenes complexes.
2. **Acoplament entre renderitzat i efectes visuals:** Qualsevol visualització gràfica pesada sobre el mateix fil de la interfície WinForms competia amb el temporitzador de fotogrames i podia introduir micro-talls en el búfer d'àudio.
3. **Creixement del codi d'interfície:** Els inspectors de VRAM, OAM, CPU i oscil·loscopi compartien un mateix espai de noms monolític difícil de depurar.

---

## 2. Decisions Tècniques i Problemes Resolts

### A. Partició en Nucli C# (`core\*.cs`) + Mòduls UI (`ui\*.ps1`)

* **Solució adoptada:** Es va extreure tot el motor crític (CPU SM83, PPU DMG/CGB, APU de 4 canals, controladors MBC1/MBC3/MBC5, `GbCanvas` i `EmulatorRunner`) a classes de C# dins de `core\*.cs`, compilades en memòria a l'arrencada mitjançant `Add-Type`. La capa d'interfície i les finestres de depuració es van dividir en deu mòduls seqüencials dins de `ui\*.ps1`.
* **Resultat:** L'emulació s'executa com a codi IL natiu de .NET amb accés directe a matrius de píxels i mostres d'àudio, mentre que la interfície WinForms manté la flexibilitat d'editar formularis, menús i dreceres en temps real sense dependències externes.

### B. Desacoblament de Visualitzadors mitjançant *Named Pipes* (`GBMV` v1)

* **Problema trobat:** Renderitzar efectes gràfics complexos (com malles 3D o mandales reactius a la música) dins del mateix procés de l'emulador saturava el fil d'interfície GDI+. A més, les primeres proves de telemetria presentaven desajustos en els desplaçaments (*offsets*) de memòria d'alguns canals d'àudio.
* **Solució adoptada:** Es va implementar un servidor de *Named Pipe* asíncron (`core\ApuMusicPipe.cs`) que emet una estructura binària fixa de **128 bytes** (`GBMV` v1) un cop per fotograma. Es van validar i alinear els *offsets* dels 4 canals (incloent-hi les 32 mostres de la `Wave RAM` del canal 3 i la freqüència/amplada LFSR del canal 4) i es van implementar els visualitzadors externs (`visualizers\*.ps1`) com a processos independents accelerats per **Direct3D 9**.
* **Resultat:** L'emulador manté 60 FPS estables tant si hi ha un visualitzador Direct3D 9 obert a pantalla completa com si no n'hi ha cap de connectat (cas en què el servidor descarta l'enviament amb cost pràcticament nul).

### C. Lectura Nativa de ROMs `.zip` en Memòria

* **Problema trobat:** Els usuaris habitualment emmagatzemen les col·leccions de ROMs comprimides en `.zip`. Descomprimir-les a una carpeta temporal trencava l'associació amb els fitxers `.sav`, `.sym` i `.cht` o deixava residus al disc.
* **Solució adoptada:** Es va centralitzar la lectura de cartutxos a `Get-RomBytes` (`ui\02-RomAndSaves.ps1`) utilitzant `System.IO.Compression.ZipFile` i `MemoryStream`. L'extracció es fa íntegrament en memòria RAM, però l'emulador conserva la ruta del `.zip` com a referència del cartutx perquè els desats i símbols continuïn llegint-se i escrivint-se al costat del fitxer comprimit.
* **Resultat:** Suport transparent tant des del menú **Arxiu → Obrir ROM (.gb/.gbc/.zip)...** com per arrossegament (*Drag & Drop*) sobre la finestra.

---

## 3. Lliçons Apreses i Millores Futures

* **Contractes binaris estables:** Definir una trama fixa de 128 bytes amb capçalera màgica i versió (`GBMV` v1) facilita que nous visualitzadors en PowerShell, C# o Python es puguin connectar al *pipe* sense modificar el nucli de l'emulador.
* **Properes millores previstes:**
  * **Suport multiclient al servidor de *Named Pipe*:** Permetre que diversos visualitzadors Direct3D 9 es connectin simultàniament a la mateixa instància de l'emulador.
  * **Ampliació de mètriques de telemetria:** Aprofitar els 32 bytes reservats al final de la trama `GBMV` per exposar dades addicionals de *panning* estèreo i detecció de *beats*.

---

*Documentació actualitzada amb el suport de Gemini.*