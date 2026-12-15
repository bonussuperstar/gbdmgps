# Postmortem d'evolució: Game Boy DMG / Color en PowerShell (`v1` → `v9-CGB`)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![Hardware](https://img.shields.io/badge/Hardware-DMG--01%20%7C%20CGB-88C070)
![Core](https://img.shields.io/badge/Core-C%23%20via%20Add--Type-68217A)
![AI Generated](https://img.shields.io/badge/AI%20Generated-Gemini-8E75B2?logo=googlegemini&logoColor=white)

Registre tècnic de l'evolució de l'emulador des del primer prototip monolític (`v1`) fins a l'arquitectura modular amb suport complet de **Game Boy Color** i suite de depuració de 7 eines (`v9-CGB`), documentant objectius, millores i incidències reals trobades en cada iteració.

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
    V7 --> V8["v8-Dev · GbDmgV8Dev<br/>.sym + OAM + Cheats + Trace + Recents"]
    V8 --> V9["v9-CGB · GbCgbV9Dev<br/>Modular core/ui + CGB + RTC 48B + WRAM 8B"]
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
| **v8-Dev** | `GbDmgV8Dev` | Eines avançades + Recents (Fase 3) | Símbols `.sym`, OAM 4×, Cercador RAM/Cheats, Trace, 4 ROMs recents | `ArgumentNullException` a `AddRange` en inserir el menú de recents |
| **v9-CGB** | `GbCgbV9Dev` | Modularització + Game Boy Color | `core/`+`ui/`, `Build-SingleFile`, CGB complet, `GBST v3`, RTC 48 B, WRAM 8 bancs | `MethodCountCouldNotFindBest` per fitxer `.cs` sense desar + memòria cau d'`Add-Type` |

---

## v1 (`GbDmg`) — El prototip mínim viable

* **Què pretenia:** Demostrar que una consola real de 8 bits (4,19 MHz) es pot emular a velocitat completa dins d'un únic `.ps1` sense DLL externes, delegant el nucli a C# (`Add-Type`) i deixant WinForms a PowerShell.
* **Què va fallar (Postmortem):** En provar *Tetris*, la imatge tremolava per quatre causes acumulades: manca de doble *buffer* sincronitzat a VBlank, `WM_TIMER` (~15,6 ms) + `LockBits` al camí calent de PowerShell, escalat decimal amb *Nearest Neighbor* sota High-DPI i parpelleig real de 30 Hz sense inèrcia LCD.

---

## v2 (`GbDmgV2`) — Arquitectura multifil i vídeo estable

* **Millores:** Doble *buffer* a VBlank (`LY == 144`) amb tolerància `lcdOffFrames`, fil dedicat `EmulatorRunner` amb `Interlocked.Exchange`, VSync via `DwmFlush()`, `GbCanvas` sobre memòria *pinned*, *LCD Ghosting* (`F5`) i escalat enter exacte (`F6`).
* **Què va fallar:** `[uint32]0xFFE0F8D0` provocava `InvalidCastIConvertible` a PowerShell en interpretar el literal amb bit de signe a 1 com a `Int32` negatiu.

---

## v3 (`GbDmgV3`) i v4 (`GbDmgV4`) — APU de 4 canals i sortida `waveOut` fiable

* **Millores (`v3`):** Síntesi completa CH1–CH4, *boxcar downsampling*, filtre passa-alts, `WaveOutPlayer` sobre `winmm.dll` i Dynamic Rate Control (±1,5%).
* **Què va fallar (`v3`):** Àudio mut per `CALLBACK_EVENT` amb `SafeWaitHandle` i manca d'observabilitat dels codis d'error de `winmm.dll`.
* **Resolució (`v4`):** Reescriptura amb `CALLBACK_NULL` i *fallback* de dispositiu, to de prova de 440 Hz, finestra de diagnòstic, indicador `[SO]` i paletes en RGB de 24 bits positius (`0xE0F8D0`).

---

## v5 (`GbDmgV5`) — XInput, Save States, MBC2 i auto-desat `.sav`

* **Millores:** `XInputReader` (1.4 → 1.3 → 9.1.0, convivència `kb & pad`, mode Xbox/Nintendo), Save States binaris (5 ranures, *hash* FNV-1a), suport MBC2 i auto-desat `.sav` en calent (`ConsumeDirtySaveRam(1500)`).
* **Incidències resoltes:** Error `CS0165` silenciós a `Add-Type` (`XINPUT_STATE st;` sense inicialitzar sense `-ErrorAction Stop`) resolt amb `new XINPUT_STATE()` i `try/catch` bloquejant; barra d'estat il·legible resolta amb tema fosc explícit.

---

## v6-Dev (`GbDmgV6Dev`) — Suite Dev Fase 1 (VRAM, Sèrie i Oscil·loscopi)

* **Millores:** Menú **Dev** amb finestres no modals refrescades a ~20 Hz (`devTimer`), Visor VRAM i Tilemaps (`Ctrl+1`) + commutadors de capes PPU, Consola del Port Sèrie (`Ctrl+2`), Oscil·loscopi APU de 4 canals + Wave RAM (`Ctrl+3`) i Save States `GBST v2`.
* **Incidència resolta:** `PropertyNotFound` en passar el ratolí sobre el visor VRAM perquè els *callbacks* WinForms de PowerShell no capturen variables locals de funcions. Resolt unificant tots els controls a `$script:*` i usant `$s` (*sender*).

---

## v7-Dev (`GbDmgV7Dev`) — Suite Dev Fase 2 (Depurador CPU, Editor Hex i Config JSON)

* **Millores:** Depurador de CPU Sharp SM83 (`Ctrl+4`) amb desassemblador, registres/flags/pila, *Step Into/Over/Scanline/Frame* i *Breakpoints/Watchpoints* O(1); Editor Hexadecimal (`Ctrl+5`, `PeekByteInternal` + `PokeByte`); persistència `GameBoyDMG_config.json` i `.gitignore`.
* **Ajust d'ergonomia:** La finestra inicial (`760×520`) tallava la darrera línia (`Cicles:`) sota High-DPI; ampliada a `780×680` redimensionable amb `Anchor`, caixa de registres ampliada i 36 línies de desassemblador.

---

## v8-Dev (`GbDmgV8Dev`) — Suite Dev Fase 3 (`.sym`, OAM, Cheats, Trace i ROMs recents)

* **Millores:** Carregador `.sym` (RGBDS/GBDK/BGB), Inspector OAM 4× (`Ctrl+6`), Cercador RAM/Cheats + `.cht` (`Ctrl+7`), Trace Logger amb *buffer* de 64 KB i historial de les 4 últimes ROMs (`RecentRoms` al JSON).
* **Incidències resoltes:**
  1. `ArgumentNullException` a `$mFile.DropDownItems.AddRange` en editar manualment un fitxer de més de 1.500 línies (va evidenciar el límit pràctic d'editar un únic `.ps1` monolític i va motivar la modularització de la `v9-CGB`).
  2. Extracció de `PokeByteUnlocked` sota `inPoke = true` per evitar doble `lock` sobre `emuLock` i falsos *watchpoints* en congelar cheats dins de `RunFrame`.

---

## v9-CGB (`GbCgbV9Dev`) — Modularització (`core/` + `ui/`) i Game Boy Color

* **Què pretenia:** Dividir el projecte en mòduls petits i fàcils de mantenir sense perdre la possibilitat de generar un sol `.ps1` per a `ps2exe`, i afegir suport complet de **Game Boy Color** i rellotge **RTC persistent** per a jocs de 2a generació (*Pokémon Or / Plata / Cristall*, *Link's Awakening DX*, *Tetris DX*).
* **Millores respecte a v8-Dev:**
  * **Modularització real:** 10 fitxers `.cs` (`partial class Emulator` + àudio/entrada/canvases/runner) a `core/`, 10 mòduls `.ps1` a `ui/`, carregador `GameBoyCGB_Dev.ps1` i empaquetador `Build-SingleFile.ps1`.
  * **Maquinari CGB complet (`Emulator.Cgb.cs` + `Emulator.Ppu.cs`):** detecció `0x0143` + mode DMG forçat per a híbrids, 16 KB VRAM (`VBK`), 32 KB WRAM (`SVBK`), doble velocitat 8,38 MHz (`KEY1` + `STOP`) amb `StepSubsystems()` dividint cicles de PPU/APU/Sèrie a `c >> 1`, GDMA/HDMA (`0xFF51`–`0xFF55`), 128 B CRAM RGB555 amb correcció de color LCD commutable en calent, atributs del Banc 1 de VRAM i prioritat d'sprites CGB per índex OAM.
  * **Save States `GBST v3` i RTC persistent de 48 bytes:** serialització completa de tots els bancs i registres CGB/RTC (retrocompatible amb `v1`/`v2`), més peu estàndard de 48 bytes (i lectura de 44 B) al final dels `.sav` amb avanç fora de línia.
  * **Suite Dev adaptada a color i bancs:** nou control `CgbPaletteCanvas` (16 paletes CRAM) i selector de Banc VRAM 0/1 al Visor VRAM (`Ctrl+1`), OAM en color real (`Ctrl+6`), `WRAM0`/`WRAMX` a Hex (`Ctrl+5`), `VBK`/`SVBK`/`CGB 2x` al Depurador (`Ctrl+4`) i **Cercador de RAM / Cheats de 8 bancs WRAM (32 KB)** amb congelació bancada `BB:AAAA` (`Ctrl+7`).
* **Incidència real detectada en provar-ho (Postmortem):**
  * **Símptoma:** `MethodCountCouldNotFindBest` en prémer *Nou (Desconegut)* al Cercador de RAM (`RamSearchNew` amb 4 arguments).
  * **Causa doble:** `core/Emulator.Debug.cs` havia quedat sense desar a l'editor (mantenint la signatura antiga de 3 arguments), i en executar scripts modulars dins la mateixa consola PowerShell, la guàrdia `if (-not ([PSTypeName]'GbCgbV9Dev.Emulator').Type)` reutilitza en memòria l'ensamblat C# ja carregat per `Add-Type`.
  * **Resolució i pràctica incorporada:** verificació de desat amb `Select-String` i execució de proves de canvis C# sempre en un procés net (`powershell -NoProfile -ExecutionPolicy Bypass -File .\GameBoyCGB_Dev.ps1`).

---

## Postmortem addicional: visor web (`docs/index.html`)

* **Símptoma:** `No s'ha pogut carregar ./GUIA_TECNICA.md` amb `Cannot read properties of undefined (reading 'highlightElement')`.
* **Causa:** CDN d'Highlight.js apuntant al mòdul Node/CommonJS en lloc del *bundle* de navegador i `fetch()` compartint el `try/catch` del renderitzat.
* **Correcció:** *bundles* de navegador, comprovacions defensives (`window.hljs`, `window.mermaid`), botó **GitHub** autodetectat a `*.github.io` i navegació directa **Guia** / **Postmortem**.

---

## Lliçons tècniques clau

1. **Desacobla sempre els fils en temps real de WinForms:** el salt més gran (`v1` → `v2`) va ser moure el bucle a un fil C# dedicat amb memòria *pinned* i VSync via `DwmFlush`.
2. **Modularitza abans que un sol fitxer superi el llindar d'edició manual:** passar a `core/*.cs` (`partial class`) + `ui/*.ps1` + `Build-SingleFile.ps1` ha eliminat els errors d'inserció manual sense renunciar al fitxer únic per a `ps2exe`.
3. **Separa el rellotge de CPU del rellotge base en arquitectura CGB:** centralitzar `StepSubsystems(cpuCycles)` amb `baseCycles = doubleSpeed ? (cpuCycles >> 1) : cpuCycles` evita desincronitzacions entre Timers, PPU, APU i *stepping* del depurador.
4. **Dissenya el *debugging* amb cost zero en repòs i procés net en compilar C#:** taules O(1) darrere booleans volàtils mantenen els 60 FPS intactes, i llançar un procés PowerShell net garanteix que `Add-Type -Path` recarregui sempre els darrers canvis de `core/*.cs`.