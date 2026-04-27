# Orpheus & Eurydice Rhythm Game

A rhythm game where two players must hit notes in sync with a musical track. The game supports both **MIDI controllers** (keyboards/pads) and standard **QWERTY keyboards**.

## **Core Features**
* Seamlessly switch between MIDI hardware and Keyboard mapping.
* Uses `#load` for embedding assets (textures, sounds, JSON) directly into the binary.
* Real-time MIDI event parsing and timestamp synchronization.

* **Language:** [Odin](https://odin-lang.org/)
* **Graphics:** [Raylib](https://www.raylib.com/) (via `vendor:raylib`)
* **Audio:** Raylib Audio (Vorbis/OGG support)
* **Input:** [PortMIDI](http://portmedia.sourceforge.net/portmidi/) (via `vendor:portmidi`)

---

# **Project Structure**
* **Shared Memory:** The `shared` global struct manages resources, MIDI streams, and screen scaling.
* **State Machine:** Uses a `union` (`ProgramState`) to transition between:
    * `MainMenu`
    * `IntroCutscene`
    * `Gameplay`
    * `GameWin` / `GameLose`
* **Note System:** Logic is driven by `eurydice.json` and `orpheus.json` which contain MIDI timestamps and note values.

---

# **Build & Run**
1.  Ensure you have the [Odin Compiler](https://odin-lang.org/docs/install/) installed. (At least version 2026-04)
2.  Run the following command:

```bash
odin run . 
```

3.  You can add `-subsystem:windows` argument to hide the terminal.

