# Postmortem d'evolució: Game Boy DMG en PowerShell (`v1` → `v7-Dev`)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Core](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Registre tècnic de l'evolució de l'emulador des del primer prototip funcional (`v1`) fins a la suite completa de depuració (`v7-Dev`), detallant què buscava cada iteració, quines millores va introduir i quins errors reals van aparèixer en provar-lo.

> **Nota d'autoria:** El codi de totes les versions i aquest document han estat creats per **Gemini**.

---

## Resum d'iteracions

```mermaid
flowchart LR
    V1["v1 · GbDmg<br/>Prototip CPU+PPU"] --> V2["v2 · GbDmgV2<br/>Fil dedicat + VSync"]
    V2 --> V3["v3 · GbDmgV3<br/>APU 4 canals + waveOut"]
    V3 --> V4["v4 · GbDmgV4<br/>CALLBACK_NULL + Diagnòstic"]
    V4 --> V5["v5 · GbDmgV5<br/>XInput + Save States + MBC2"]
    V5 --> V6["v6-Dev · GbDmgV6Dev<br/>VRAM + Sèrie + Oscil·loscopi"]
    V6 --> V7["v7-Dev · GbDmgV7Dev<br/>CPU Debugger + Hex + JSON"]
```

| Versió | Espai de noms | Objectiu principal | Millora clau | Problema crític detectat |
| :--- | :--- | :--- | :--- | :--- |
| **v1** | `GbDmg` | Prova de concepte funcional | CPU SM83 + PPU + MBC1/3/5 en un sol `.ps1` | Tremolor sever, *tearing* i *judder* de vídeo |
| **v2** | `GbDmgV2` | Vídeo sòlid a 60 FPS | Fil C# dedicat, doble *buffer* a VBlank, `DwmFlush`, `GbCanvas` | Error de *cast* `[uint32]` a la definició de paletes (sense àudio) |
| **v3** | `GbDmgV3` | Integrar APU de 4 canals | Síntesi completa + `waveOut` + Dynamic Rate Control | Àudio mut per `CALLBACK_EVENT` i manca de diagnòstic |
| **v4** | `GbDmgV4` | Àudio fiable i observable | `CALLBACK_NULL`, to 440 Hz, telemetria, paletes RGB 24-bit | Sense gamepad, sense Save States i `.sav` només en sortir |
| **v5** | `GbDmgV5` | Emulador complet d'ús diari | XInput, Save States (5 ranures), MBC2, auto-desat `.sav` | Error `CS0165` silenciós a `Add-Type` i barra d'estat il·legible |
| **v6-Dev** | `GbDmgV6Dev` | Visibilitat PPU/Sèrie/APU (Fase 1) | Visor VRAM/Tilemaps, Consola Sèrie, Oscil·loscopi 4 canals | Error d'àmbit (`PropertyNotFound`) en *callbacks* de funcions PS |
| **v7-Dev** | `GbDmgV7Dev` | Depuració interactiva + Config (Fase 2) | Depurador CPU SM83, BP/WP O(1), Editor Hex, config JSON | Finestra del depurador massa curta (tallava la línia `Cicles:`) |

---

## v1 (`GbDmg`) — El prototip mínim viable

* **Què pretenia:** Demostrar que una consola real de 8 bits (4,19 MHz) es pot emular a velocitat completa dins d'un únic fitxer `.ps1` sense DLL externes, delegant el nucli a C# (`Add-Type`) i deixant WinForms a PowerShell.
* **Què feia:** CPU Sharp SM83 completa, PPU per *scanline* (160×144), MBC0/1/3/5, càrrega/desat `.sav` en obrir/tancar, arrossegar i deixar anar i 4 paletes (APU com a *stubs* muts).
* **Què va fallar (Postmortem):**
  En provar-lo amb *Tetris*, la imatge tremolava severament per **quatre causes acumulades**:
  1. **Sense sincronització a VBlank:** `RunFrame()` comptava 70.224 cicles fixos sobre un únic `FrameBuffer`, causant *tearing* i flaixos blancs quan el joc apagava breument l'LCD.
  2. **`WM_TIMER` + PowerShell al camí calent:** granularitat de ~15,6 ms i `Bitmap.LockBits()`/`Marshal.Copy()` des de PowerShell en cada fotograma.
  3. **Escalat no enter amb *Nearest Neighbor*:** factors decimals per High-DPI que deformaven píxels durant l'*scroll*.
  4. **Parpelleig real de 30 Hz:** sprites alternats sense la inèrcia de l'LCD original.

---

## v2 (`GbDmgV2`) — Arquitectura multifil i vídeo estable

* **Què pretenia:** Eliminar d'arrel els defectes visuals de la `v1` i treure PowerShell del bucle de 60 FPS.
* **Millores respecte a v1:** Doble *buffer* a VBlank (`LY == 144`) amb tolerància `lcdOffFrames`, fil dedicat `EmulatorRunner` amb `Interlocked.Exchange`, VSync via `DwmFlush()`, control natiu `GbCanvas` sobre memòria *pinned* amb `ControlStyles.Opaque`, *LCD Ghosting* (`F5`) i escalat enter exacte (`F6`).
* **Què va fallar (Postmortem):**
  * **Error de *cast* a paletes:** en escriure `[uint32]0xFFE0F8D0`, PowerShell avaluava el literal de 32 bits amb el bit de signe a 1 com a `Int32` negatiu i llençava `InvalidCastIConvertible`. Continuava sense àudio.

---

## v3 (`GbDmgV3`) — Síntesi d'àudio (APU) i `waveOut`

* **Què pretenia:** Implementar l'APU completa de 4 canals amb sortida PCM estèreo a 44,1 kHz sense dependències externes ni trencar el VSync.
* **Millores respecte a v2:** Classe `Apu` (512 Hz *Frame Sequencer*, CH1–CH4, *boxcar downsampling* i filtre passa-alts), `WaveOutPlayer` amb 6 buffers *pinned* sobre `winmm.dll`, Control Dinàmic de Freqüència (±1,5%) i commutadors per canal.
* **Què va fallar (Postmortem):**
  * **Àudio completament mut** per dues causes: `CALLBACK_EVENT` passant un `SafeWaitHandle` de .NET a Win32 amb manipulació manual de `WHDR_DONE`, i **manca d'observabilitat** (els codis d'error de `winmm.dll` no s'exposaven a la UI).

---

## v4 (`GbDmgV4`) — Àudio robust, diagnòstic i correcció de tipus

* **Què pretenia:** Resoldre el silenci de la `v3`, fer observables els errors d'àudio i netejar el error de les paletes.
* **Millores respecte a v3:** `WaveOutPlayer` reescrit amb `CALLBACK_NULL` i *fallback* de dispositiu, menú **Provar so (to 440 Hz)**, finestra **Diagnòstic d'àudio**, indicador `[SO]` a la barra d'estat i paletes en RGB de 24 bits positius (`0xE0F8D0`).
* **Mancances detectades (Postmortem):** Vídeo i àudio ja eren estables, però faltaven comandament XInput, *Save States*, MBC2 i auto-desat en calent del `.sav`.

---

## v5 (`GbDmgV5`) — XInput, Save States, MBC2 i auto-desat

* **Què pretenia:** Convertir l'emulador en una eina completa d'ús diari.
* **Millores respecte a v4:** `XInputReader` (1.4 → 1.3 → 9.1.0, convivència `kb & pad`, disposició Xbox/Nintendo), Save States binaris de 5 ranures amb *hash* FNV-1a (`F9`/`F10`), suport MBC2 i auto-desat `.sav` en calent (`ConsumeDirtySaveRam(1500)`).
* **Què va fallar inicialment (corregit a la v5 final):**
  1. **Error `CS0165` silenciós a `Add-Type`:** `XINPUT_STATE st;` sense inicialitzar feia fallar la compilació C#; sense `-ErrorAction Stop`, l'script seguia executant-se amb objectes `$null` i generava errors en cascada. Resolt amb `new XINPUT_STATE()` i `try/catch` bloquejant.
  2. **Barra d'estat il·legible:** en heretar `$form.BackColor = Black` amb text fosc del sistema. Resolt amb tema fosc explícit (`RGB(30,30,30)` i text `Gainsboro`/`White`).

---

## v6-Dev (`GbDmgV6Dev`) — Suite Dev Fase 1 (VRAM, Sèrie i Oscil·loscopi)

* **Què pretenia:** Afegir visibilitat en temps real sobre els tres grans subsistemes (PPU, Port Sèrie i APU) sense perdre els 60 FPS ni carregar el codi principal.
* **Millores respecte a v5:**
  * Menú **Dev** amb finestres no modals refrescades a ~20 Hz (`devTimer`).
  * **Visor VRAM i Tilemaps (`Ctrl+1`):** 384 *tiles* + *tilemap* 256×256 amb rectangle vermell *wrap-around* de `SCX`/`SCY`, inspecció per ratolí i commutadors de capes PPU (`Background`, `Window`, `Sprites`).
  * **Consola del Port Sèrie (`Ctrl+2`):** transferència sèrie real de `0xFF01`/`0xFF02` (4.096 cicles + IRQ `0x08`) amb sortida ASCII/HEX per als tests de Blargg.
  * **Oscil·loscopi APU (`Ctrl+3`):** 4 *ring buffers* sense bloquejos amb *trigger* d'ona i visor de barres de les 32 mostres de **Wave RAM**.
  * Save States actualitzats a **`GBST v2`** (retrocompatibles amb `v1`) incloent l'estat del port sèrie.
* **Què va fallar en provar-ho (Postmortem):**
  * **Error `PropertyNotFound` en passar el ratolí sobre el visor VRAM:** en PowerShell, els *scriptblocks* d'esdeveniments WinForms (`Add_MouseMove`, `Add_Click`, `Add_CheckedChanged`) no capturen les variables locals de la funció que els crea (`$hoverLbl`, `$cmbMap`, `$tb`, etc.), que valien `$null` en disparar-se l'esdeveniment.
  * **Correcció:** unificació sistemàtica de tots els controls i referències compartides a l'àmbit `$script:*` i ús del paràmetre `$s` (*sender*) a tots els *callbacks* de la `v6-Dev` i posteriors.

---

## v7-Dev (`GbDmgV7Dev`) — Suite Dev Fase 2 (Depurador CPU, Editor Hex i Config JSON)

* **Què pretenia:** Passar de la inspecció passiva a la depuració interactiva completa i fer persistents les preferències de l'usuari.
* **Millores respecte a v6-Dev:**
  * **Depurador de CPU Sharp SM83 (`Ctrl+4`):** desassemblador complet (base + `0xCB`), vista de registres/flags/bancs/pila, **Step Into (`F11`)**, **Step Over (`F8`)**, **Step Scanline**, **Step Frame (`F7`)**, i **Breakpoints (`PC`) / Watchpoints (`Write`)** en arrays `bool[65536]` amb cost O(1).
  * **Visor i Editor Hexadecimal (`Ctrl+5`):** lectura sense efectes secundaris (`PeekByteInternal`) dels 64 KB, salts ràpids per regió, edició en calent (`PokeByte` amb protecció `inPoke` contra falsos *watchpoints*) i creació ràpida de *watchpoints*.
  * **Configuració persistent (`GameBoyDMG_config.json`):** desa i restaura paleta, volum, silenci, opcions de vídeo i mode de botons del comandament, compatible amb execució en `.ps1` i compilació `ps2exe`.
  * **`.gitignore` dedicat:** evita pujar ROMs, `.sav`, `.st*`, `GameBoyDMG_config.json` o executables `.exe`.
* **Ajustos d'ergonomia detectats (Postmortem):**
  * En la primera revisió del Depurador CPU (`760×520`), la caixa de **Registres i Flags** (`128 px`) tallava la darrera línia (`Cicles:`) sota escalat High-DPI i el desassemblador quedava curt (24 línies).
  * **Correcció:** ampliació de la finestra a **`780×680`** redimensionable amb `Anchor`, caixa de registres ampliada a `184 px`, desassemblador estès a `560 px` (**36 instruccions**) i pila/breakpoints reajustats proporcionalment.

---

## Postmortem addicional: visor web (`docs/index.html`)

* **Símptoma:** `No s'ha pogut carregar ./GUIA_TECNICA.md` amb `Cannot read properties of undefined (reading 'highlightElement')` tot i que el fitxer existia.
* **Causa:** la URL del CDN d'Highlight.js apuntava al mòdul Node/CommonJS en lloc del *bundle* de navegador (`cdn-release/build/highlight.min.js`), i `fetch()` compartia el mateix `try/catch` que el renderitzat.
* **Correcció:** canvi als *bundles* de navegador, comprovacions defensives (`window.hljs`, `window.mermaid`) i botó **GitHub** a la barra superior amb autodetecció d'URL a `*.github.io`.

---

## Lliçons tècniques clau

1. **Desacobla sempre els fils en temps real de WinForms:** el salt més gran del projecte (`v1` → `v2`) va ser moure el bucle a un fil C# dedicat amb memòria *pinned* i VSync per `DwmFlush`.
2. **No emmascaris mai errors de frontera:** tant a `Add-Type` (`v5`), com a `winmm.dll` (`v3`), com als CDN (`index.html`), un error silenciós d'inicialització produeix símptomes confusos molt més avall.
3. **Àmbits explícits a PowerShell WinForms:** dins d'esdeveniments creats des de funcions (`v6-Dev`), utilitza sempre `$s` (*sender*) i `$script:*` per evitar referències `$null` diferides.
4. **Dissenya el *debugging* amb cost zero en reposat:** guardar *breakpoints*/*watchpoints* en taules O(1) darrere d'un booleà volàtil i capturar l'oscil·loscopi només quan la finestra és oberta permet tenir un entorn de desenvolupament complet sense sacrificar els 60 FPS.