#+feature dynamic-literals
package game

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import midi "vendor:portmidi"
import rl "vendor:raylib"

// -SHARED MEMORY
SharedState :: struct {
	midi_stream:            midi.Stream,
	midi_event_buffer:      [^]midi.Event,
	detected_device_id:     midi.DeviceID,
	control_type:           enum {
		None,
		Midi,
		Keyboard,
	},
	program_state:          ProgramState,
	next_transition:        StateTransition,
	resources:              Resources,
	fade_transitions:       [dynamic]FadeTransition,
	world_to_screen_scale:  f32,
	world_to_screen_offset: [2]f32,
}

Resources :: struct {
	font:         rl.Font,
	tileset:      rl.Texture2D,
	images:       map[string]rl.Texture2D,
	sprite_rects: map[string]rl.Rectangle,
	sounds:       map[string]rl.AudioStream,
}

FadeTransition :: struct {
	transition_start_time: f64,
	transition_end_time:   f64,
}

schedule_transition :: proc(start, duration: f64) {
	append(
		&shared.fade_transitions,
		FadeTransition{transition_start_time = start, transition_end_time = start + duration},
	)
}

MIDI_EVENT_BUFFER_SIZE: i32 = 1024
DEFAULT_SHARED_STATE :: SharedState {
	detected_device_id = -1,
}

shared: SharedState = DEFAULT_SHARED_STATE

// -MIDI SECTION

midi_time_proc :: proc "c" (_: rawptr) -> midi.Timestamp {
	return midi.Timestamp(rl.GetTime() * 1000) // Convert seconds to milliseconds
}


// Returns true if an MIDI input device is found, false otherwise
// Automatically initializes and terminates the portmidi
// Get the device ID from "detected_device_id" variable
try_init_midi_device :: proc() -> bool {
	if err := midi.Initialize(); err != .NoError {
		fmt.panicf("Failed to initialize MIDI: %v", midi.GetErrorText(err))
	}

	device_count := midi.CountDevices()

	for i in 0 ..< device_count {
		device_info := midi.GetDeviceInfo(midi.DeviceID(i))
		if device_info.input {
			shared.detected_device_id = midi.DeviceID(i)
			shared.midi_event_buffer = make([^]midi.Event, MIDI_EVENT_BUFFER_SIZE)
			shared.control_type = .Midi
			midi.OpenInput(
				&shared.midi_stream,
				shared.detected_device_id,
				nil,
				MIDI_EVENT_BUFFER_SIZE,
				midi_time_proc,
				nil,
			)

			return true
		}
	}

	if err := midi.Terminate(); err != .NoError {
		fmt.panicf("Failed to terminate MIDI: %v", midi.GetErrorText(err))
	}

	return false
}

deinit_midi_device :: proc() {
	shared.detected_device_id = -1
	if err := midi.Close(shared.midi_stream); err != .NoError {
		fmt.panicf("Failed to close MIDI stream: %v", midi.GetErrorText(err))
	}
	if err := midi.Terminate(); err != .NoError {
		fmt.panicf("Failed to terminate MIDI: %v", midi.GetErrorText(err))
	}

	shared.control_type = .None
	if shared.midi_event_buffer != nil {
		free(shared.midi_event_buffer)
		shared.midi_event_buffer = nil
	}
}

NoteStatus :: distinct u8
StatusNoteOff: NoteStatus = 0x80
StatusNoteOn: NoteStatus = 0x90
NoteInfo :: struct {
	status:   NoteStatus,
	note:     u8, // 36 is C3
	velocity: u8,
}

note_from_winmm_message :: proc(message: midi.Message) -> NoteInfo {
	return NoteInfo {
		status = NoteStatus(message & 0xFF),
		note = u8((message >> 8) & 0xFF),
		velocity = u8((message >> 16) & 0xFF),
	}
}

gameplay_input_from_note :: proc(note: u8) -> GameplayInput {
	for keybind, i in ACTOR_ONE_KEYBINDS {
		if keybind.note == note {
			return GameplayInput(0x00 | i) // Actor 1 inputs are 0x00 to 0x0F (max)
		}
	}

	for keybind, i in ACTOR_TWO_KEYBINDS {
		if keybind.note == note {
			return GameplayInput(0x10 | i) // Actor 2 inputs are 0x10 to 0x1F (max)
		}
	}

	return INVALID_GAMEPLAY_INPUT
}

gameplay_input_from_key :: proc(key: rl.KeyboardKey) -> GameplayInput {
	for keybind, i in ACTOR_ONE_KEYBINDS {
		if keybind.key == key {
			return GameplayInput(0x00 | i) // Actor 1 inputs are 0x00 to 0x0F (max)
		}
	}

	for keybind, i in ACTOR_TWO_KEYBINDS {
		if keybind.key == key {
			return GameplayInput(0x10 | i) // Actor 2 inputs are 0x10 to 0x1F (max)
		}
	}

	return INVALID_GAMEPLAY_INPUT
}

KEY_STR_MAP := map[GameplayInput]string {
	0x00 = "1",
	0x01 = "2",
	0x02 = "3",
	0x03 = "4",
	0x04 = "5",
	0x05 = "6",
	0x06 = "7",
	0x07 = "8",
	0x08 = "9",
	0x09 = "0",
	0x10 = "Q",
	0x11 = "W",
	0x12 = "E",
	0x13 = "R",
	0x14 = "T",
	0x15 = "Y",
	0x16 = "U",
	0x17 = "I",
	0x18 = "O",
	0x19 = "P",
}

NOTE_STR_MAP := map[GameplayInput]string {
	0x00 = "A#4",
	0x01 = "B4",
	0x02 = "C5",
	0x03 = "D5",
	0x04 = "D#5",
	0x05 = "F5",
	0x06 = "G5",
	0x07 = "G#5",
	0x08 = "A#5",
	0x09 = "C6",
	0x10 = "G2",
	0x11 = "G#2",
	0x12 = "A#2",
	0x13 = "B2",
	0x14 = "C3",
	0x15 = "C#3",
	0x16 = "D3",
	0x17 = "D#3",
	0x18 = "F3",
	0x19 = "G3",
}

INPUT_MIDI_MAP := map[GameplayInput]i32 {
	0x00 = 70, //"A#4",
	0x01 = 71, //"B4",
	0x02 = 72, //"C5",
	0x03 = 74, //"D5",
	0x04 = 75, //"D#5",
	0x05 = 77, //"F5",
	0x06 = 79, //"G5",
	0x07 = 80, //"G#5",
	0x08 = 82, //"A#5",
	0x09 = 84, //"C6",
	0x10 = 43, //"G2",
	0x11 = 44, //"G#2",
	0x12 = 46, //"A#2",
	0x13 = 47, //"B2",
	0x14 = 48, //"C3",
	0x15 = 49, //"C#3",
	0x16 = 50, //"D3",
	0x17 = 51, //"D#3",
	0x18 = 53, //"F3",
	0x19 = 55, //"G3",
}

is_input_minor_key :: proc(input: GameplayInput) -> bool {
	switch input {
	case 0x00:
		return true
	case 0x04:
		return true
	case 0x07:
		return true
	case 0x08:
		return true
	case 0x11:
		return true
	case 0x12:
		return true
	case 0x15:
		return true
	case 0x17:
		return true
	case:
		return false
	}
}

key_str_from_gameplay_input :: proc(input: GameplayInput) -> string {
	key_name, ok := KEY_STR_MAP[input]

	if ok do return key_name
	else do return "?"
}

note_name_from_gameplay_input :: proc(input: GameplayInput) -> string {
	key_name, ok := NOTE_STR_MAP[input]

	if ok do return key_name
	else do return "?"
}

push_event_sorted :: proc(
	to_array: ^[dynamic]GameplayInputEvent,
	elem: GameplayInputEvent,
) -> int {
	timestamp_from_event :: proc(e0, e1: GameplayInputEvent) -> slice.Ordering {
		if e0.timestamp < e1.timestamp {
			return .Less
		} else if e0.timestamp > e1.timestamp {
			return .Greater
		} else {
			return .Equal
		}
	}

	index, _ := slice.binary_search_by(to_array^[:], elem, timestamp_from_event)
	inject_at(to_array, index, elem)

	return index
}

push_midi_events_to_array :: proc(to_array: ^[dynamic]GameplayInputEvent) {
	event_count := midi.Read(shared.midi_stream, shared.midi_event_buffer, MIDI_EVENT_BUFFER_SIZE)
	if event_count > 0 {
		reserve(to_array, i32(len(to_array)) + event_count)

		for i in 0 ..< event_count {
			event := shared.midi_event_buffer[i]
			note_info := note_from_winmm_message(event.message)
			if note_info.status != StatusNoteOn do continue

			push_event_sorted(
				to_array,
				GameplayInputEvent {
					timestamp = f64(event.timestamp) / 1000,
					input = gameplay_input_from_note(note_info.note),
				},
			)

			fmt.printf(
				"MIDI Event - Timestamp: %d, Message: 0x%X\n",
				event.timestamp,
				event.message,
			)
			fmt.println("Parsed Note Info:", note_info)
		}
	} else if event_count < 0 {
		fmt.printf("Error reading MIDI input: %v\n", midi.GetErrorText(midi.Error(event_count)))
	}
}

push_keyboard_events_to_array :: proc(to_array: ^[dynamic]GameplayInputEvent) {
	key := rl.GetKeyPressed()
	for key != .KEY_NULL {
		input_validated := gameplay_input_from_key(key)
		if input_validated != INVALID_GAMEPLAY_INPUT {

			push_event_sorted(
				to_array,
				GameplayInputEvent{timestamp = rl.GetTime(), input = input_validated},
			)
		}

		key = rl.GetKeyPressed()
	}
}

Keybind :: struct {
	note: u8,
	key:  rl.KeyboardKey,
	name: cstring,
}

ACTOR_ONE_KEYBINDS := [?]Keybind {
	{note = 70, key = .ONE}, // A#4
	{note = 71, key = .TWO}, // B4
	{note = 72, key = .THREE}, // C5
	{note = 74, key = .FOUR}, // D5
	{note = 75, key = .FIVE}, // D#5
	{note = 77, key = .SIX}, // F5
	{note = 79, key = .SEVEN}, // G5
	{note = 80, key = .EIGHT}, // G#5
	{note = 82, key = .NINE}, // A#5
	{note = 84, key = .ZERO}, // C6
}

ACTOR_TWO_KEYBINDS := [?]Keybind {
	{note = 43, key = .Q}, // G2
	{note = 44, key = .W}, // G#2
	{note = 46, key = .E}, // A#2
	{note = 47, key = .R}, // B2
	{note = 48, key = .T}, // C3
	{note = 49, key = .Y}, // C#3
	{note = 50, key = .U}, // D3
	{note = 51, key = .I}, // D#3
	{note = 53, key = .O}, // F3
	{note = 55, key = .P}, // G3
}

// 0xKL where K is the actor number and L is the keybind index
GameplayInput :: distinct u8
GameplayInputEvent :: struct {
	timestamp: f64,
	input:     GameplayInput,
}
INVALID_GAMEPLAY_INPUT :: GameplayInput(0xFF)

// -DRAW FUNCTIONS

load_textures :: proc() {
	tileset_data := #load("sprites/tileset.png")
	tileset_image := rl.LoadImageFromMemory(".png", &tileset_data[0], i32(len(tileset_data)))
	shared.resources.tileset = rl.LoadTextureFromImage(tileset_image)
	rl.UnloadImage(tileset_image)

	img_title_data := #load("sprites/title.jpg")
	img_title_image := rl.LoadImageFromMemory(".jpg", &img_title_data[0], i32(len(img_title_data)))
	shared.resources.images["title"] = rl.LoadTextureFromImage(img_title_image)
	rl.UnloadImage(img_title_image)

	img_intro0_data := #load("sprites/intro0.jpg")
	img_intro0_image := rl.LoadImageFromMemory(
		".jpg",
		&img_intro0_data[0],
		i32(len(img_intro0_data)),
	)
	shared.resources.images["intro0"] = rl.LoadTextureFromImage(img_intro0_image)
	rl.UnloadImage(img_intro0_image)

	img_intro1_data := #load("sprites/intro1.jpg")
	img_intro1_image := rl.LoadImageFromMemory(
		".jpg",
		&img_intro1_data[0],
		i32(len(img_intro1_data)),
	)
	shared.resources.images["intro1"] = rl.LoadTextureFromImage(img_intro1_image)
	rl.UnloadImage(img_intro1_image)

	img_intro2_data := #load("sprites/intro2.jpg")
	img_intro2_image := rl.LoadImageFromMemory(
		".jpg",
		&img_intro2_data[0],
		i32(len(img_intro2_data)),
	)
	shared.resources.images["intro2"] = rl.LoadTextureFromImage(img_intro2_image)
	rl.UnloadImage(img_intro2_image)

	img_intro3_data := #load("sprites/intro3.jpg")
	img_intro3_image := rl.LoadImageFromMemory(
		".jpg",
		&img_intro3_data[0],
		i32(len(img_intro3_data)),
	)
	shared.resources.images["intro3"] = rl.LoadTextureFromImage(img_intro3_image)
	rl.UnloadImage(img_intro3_image)

	img_intro4_data := #load("sprites/intro4.jpg")
	img_intro4_image := rl.LoadImageFromMemory(
		".jpg",
		&img_intro4_data[0],
		i32(len(img_intro4_data)),
	)
	shared.resources.images["intro4"] = rl.LoadTextureFromImage(img_intro4_image)
	rl.UnloadImage(img_intro4_image)

	img_lose_data := #load("sprites/lose.jpg")
	img_lose_image := rl.LoadImageFromMemory(".jpg", &img_lose_data[0], i32(len(img_lose_data)))
	shared.resources.images["lose"] = rl.LoadTextureFromImage(img_lose_image)
	rl.UnloadImage(img_lose_image)

	img_win_data := #load("sprites/win.jpg")
	img_win_image := rl.LoadImageFromMemory(".jpg", &img_win_data[0], i32(len(img_win_data)))
	shared.resources.images["win"] = rl.LoadTextureFromImage(img_win_image)
	rl.UnloadImage(img_win_image)

	shared.resources.sprite_rects["game_title"] = rl.Rectangle{1128, 2778, 1872, 222}

	shared.resources.sprite_rects["background"] = rl.Rectangle{696, 0, 2304, 1296}
	shared.resources.sprite_rects["background_surface"] = rl.Rectangle{0, 0, 696, 1296}

	shared.resources.sprite_rects["eurydice0"] = rl.Rectangle{0, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice1"] = rl.Rectangle{192, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice2"] = rl.Rectangle{384, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice3"] = rl.Rectangle{576, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice4"] = rl.Rectangle{768, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice5"] = rl.Rectangle{960, 1296, 192, 384}
	shared.resources.sprite_rects["eurydice_lose"] = rl.Rectangle{1152, 1296, 192, 384}

	shared.resources.sprite_rects["orpheus0"] = rl.Rectangle{0, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus1"] = rl.Rectangle{192, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus2"] = rl.Rectangle{384, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus3"] = rl.Rectangle{576, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus4"] = rl.Rectangle{768, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus5"] = rl.Rectangle{960, 1680, 192, 384}
	shared.resources.sprite_rects["orpheus_lose"] = rl.Rectangle{1152, 1680, 192, 384}

	shared.resources.sprite_rects["wraith0"] = rl.Rectangle{1824, 1296, 216, 384}
	shared.resources.sprite_rects["wraith1"] = rl.Rectangle{1824 + 216, 1296, 216, 384}
	shared.resources.sprite_rects["wraith2"] = rl.Rectangle{1824 + 216 * 2, 1296, 216, 384}
	shared.resources.sprite_rects["wraith3"] = rl.Rectangle{1824 + 216 * 3, 1296, 216, 384}
	shared.resources.sprite_rects["wraith4"] = rl.Rectangle{1824 + 216 * 4, 1296, 216, 384}
	shared.resources.sprite_rects["wraith_smoke"] = rl.Rectangle{1824, 1680, 192, 192}

	shared.resources.sprite_rects["note0"] = rl.Rectangle{2016, 1680, 135, 192}
	shared.resources.sprite_rects["note1"] = rl.Rectangle{2016 + 135, 1680, 135, 192}
	shared.resources.sprite_rects["note2"] = rl.Rectangle{2016 + 270, 1680, 135, 192}

	shared.resources.sprite_rects["scale_line"] = rl.Rectangle{2904, 1296, 96, 786}

	shared.resources.sprite_rects["piano_actor0"] = rl.Rectangle{0, 2280, 736, 320}
	shared.resources.sprite_rects["piano_actor1"] = rl.Rectangle{736, 2280, 585, 320}

	shared.resources.sprite_rects["live0"] = rl.Rectangle{0, 2064, 216, 216}
	shared.resources.sprite_rects["live1"] = rl.Rectangle{216, 2064, 216, 216}

	shared.resources.sprite_rects["lava_pillar"] = rl.Rectangle{1344, 1296, 480, 786}

}

load_sounds :: proc() {
	bgguitar_data := #load("sounds/bg_guitar.ogg")
	bgguitar_wave := rl.LoadWaveFromMemory(".ogg", &bgguitar_data[0], i32(len(bgguitar_data)))
	bg_guitar_sound := rl.LoadSoundFromWave(bgguitar_wave)
	rl.SetAudioStreamVolume(bg_guitar_sound, 0.5)
	shared.resources.sounds["bg_guitar"] = bg_guitar_sound
	rl.UnloadWave(bgguitar_wave)

	lyrec3_data := #load("sounds/lyre_c3.ogg")
	lyrec3_wave := rl.LoadWaveFromMemory(".ogg", &lyrec3_data[0], i32(len(lyrec3_data)))
	shared.resources.sounds["lyre_c3"] = rl.LoadSoundFromWave(lyrec3_wave)
	rl.UnloadWave(lyrec3_wave)

	lyre_wrong_data := #load("sounds/lyre_wrong.ogg")
	lyre_wrong_wave := rl.LoadWaveFromMemory(
		".ogg",
		&lyre_wrong_data[0],
		i32(len(lyre_wrong_data)),
	)
	shared.resources.sounds["lyre_wrong"] = rl.LoadSoundFromWave(lyre_wrong_wave)
	rl.UnloadWave(lyre_wrong_wave)

	voicec5_data := #load("sounds/voice_c5.ogg")
	voicec5_wave := rl.LoadWaveFromMemory(".ogg", &voicec5_data[0], i32(len(voicec5_data)))
	shared.resources.sounds["voice_c5"] = rl.LoadSoundFromWave(voicec5_wave)
	rl.UnloadWave(voicec5_wave)

	voice_wrong_data := #load("sounds/voice_wrong.ogg")
	voice_wrong_wave := rl.LoadWaveFromMemory(
		".ogg",
		&voice_wrong_data[0],
		i32(len(voice_wrong_data)),
	)
	shared.resources.sounds["voice_wrong"] = rl.LoadSoundFromWave(voice_wrong_wave)
	rl.UnloadWave(voice_wrong_wave)

	wraith_die_data := #load("sounds/wraith_die.ogg")
	wraith_die_wave := rl.LoadWaveFromMemory(
		".ogg",
		&wraith_die_data[0],
		i32(len(wraith_die_data)),
	)
	shared.resources.sounds["wraith_die"] = rl.LoadSoundFromWave(wraith_die_wave)
	rl.UnloadWave(wraith_die_wave)

	lava_pillar_data := #load("sounds/lava_pillar.ogg")
	lava_pillar_wave := rl.LoadWaveFromMemory(
		".ogg",
		&lava_pillar_data[0],
		i32(len(lava_pillar_data)),
	)
	shared.resources.sounds["lava_pillar"] = rl.LoadSoundFromWave(lava_pillar_wave)
	rl.UnloadWave(lava_pillar_wave)

	menu_music_data := #load("sounds/menu_music.ogg")
	menu_music_wave := rl.LoadWaveFromMemory(
		".ogg",
		&menu_music_data[0],
		i32(len(menu_music_data)),
	)
	menu_music := rl.LoadSoundFromWave(menu_music_wave)
	rl.SetAudioStreamVolume(menu_music, 0.25)
	shared.resources.sounds["menu_music"] = menu_music
	rl.UnloadWave(menu_music_wave)

	story_intro_data := #load("sounds/story_intro.ogg")
	story_intro_wave := rl.LoadWaveFromMemory(
		".ogg",
		&story_intro_data[0],
		i32(len(story_intro_data)),
	)
	shared.resources.sounds["story_intro"] = rl.LoadSoundFromWave(story_intro_wave)
	rl.UnloadWave(story_intro_wave)

	story_win_data := #load("sounds/story_win.ogg")
	story_win_wave := rl.LoadWaveFromMemory(".ogg", &story_win_data[0], i32(len(story_win_data)))
	shared.resources.sounds["story_win"] = rl.LoadSoundFromWave(story_win_wave)
	rl.UnloadWave(story_win_wave)

	story_lose_data := #load("sounds/story_lose.ogg")
	story_lose_wave := rl.LoadWaveFromMemory(
		".ogg",
		&story_lose_data[0],
		i32(len(story_lose_data)),
	)
	shared.resources.sounds["story_lose"] = rl.LoadSoundFromWave(story_lose_wave)
	rl.UnloadWave(story_lose_wave)

}

calculate_world_to_screen :: proc() {
	w := f32(rl.GetScreenWidth())
	h := f32(rl.GetScreenHeight())

	aspect_ratio := w / h
	BASE_ASPECT_RATIO: f32 = 16.0 / 9.0
	if aspect_ratio > BASE_ASPECT_RATIO {
		shared.world_to_screen_scale = h / 900.0
		shared.world_to_screen_offset = {(w - h * BASE_ASPECT_RATIO) / 2, 0}
	} else {
		shared.world_to_screen_scale = w / 1600.0
		shared.world_to_screen_offset = {0, (h - w / BASE_ASPECT_RATIO) / 2}
	}
}

world_to_screen :: proc(world_pos: [2]f32) -> [2]f32 {
	return world_pos * shared.world_to_screen_scale + shared.world_to_screen_offset
}

screen_to_world :: proc(screen_pos: [2]f32) -> [2]f32 {
	return (screen_pos - shared.world_to_screen_offset) / shared.world_to_screen_scale
}

draw_sprite :: proc(
	name: string,
	pos: rl.Vector2,
	origin: rl.Vector2 = {0.5, 0.5},
	rotation: f32 = 0,
	scale: rl.Vector2 = {1, 1},
	color: rl.Color = rl.WHITE,
) {
	rect := shared.resources.sprite_rects[name]
	screen_coords0 := world_to_screen(pos)
	rl.DrawTexturePro(
		shared.resources.tileset,
		rect,
		rl.Rectangle {
			screen_coords0.x,
			screen_coords0.y,
			rect.width * scale.x * shared.world_to_screen_scale,
			rect.height * scale.y * shared.world_to_screen_scale,
		},
		origin * world_to_screen({rect.width, rect.height} * scale),
		rotation,
		color,
	)
}

draw_text_centered :: proc(
	text: string,
	pos: [2]f32,
	font_size: f32 = 48,
	font_spacing: f32 = 1,
	color: rl.Color = rl.WHITE,
) {

	lines := strings.split_lines(text, context.temp_allocator)

	for l, i in lines {
		line := strings.clone_to_cstring(l, context.temp_allocator)
		text_size := rl.MeasureTextEx(shared.resources.font, line, font_size, font_spacing)
		rl.DrawTextEx(
			shared.resources.font,
			line,
			world_to_screen(
				pos - (text_size / 2) + {0, (f32(i) - f32(len(lines) - 1) * 0.5) * font_size},
			),
			font_size * shared.world_to_screen_scale,
			font_spacing * shared.world_to_screen_scale,
			color,
		)
	}
}

// -UPDATE LOOPS
MainMenuState :: struct {
	device_info_text: string,
}

IntroCutsceneState :: struct {
	last_key_pressed_timestamp: f64, // to show "press enter" text
	previous_timestamp:         f64,
	current_text_index:         int,
}

Particle :: struct {
	name:           string,
	pos, vel:       rl.Vector2,
	size:           f32,
	remaining_life: f32,
	damping:        f32,
	rotation:       f32,
	rotate_speed:   f32,
}

GameplayState :: struct {
	particles:                  [dynamic]Particle,
	recieved_events:            [dynamic]GameplayInputEvent, // inputs sent by the players
	expected_events:            [dynamic]GameplayInputEvent, // inputs expected by the game
	start_time:                 f64,
	gameplay_end_timestamp:     f64,
	actor1_last_pose_timestamp: f64,
	actor2_last_pose_timestamp: f64,
	background_position:        f32,
	actor1_pose_index:          i32,
	actor2_pose_index:          i32,
	remaining_lives:            i8,
	gameplay_active:            bool,
	song_completed:             bool,
}

GameLoseState :: struct {
	start_time:            f64,
	last_key_pressed_time: f64,
}

GameWinState :: struct {
	start_time:            f64,
	last_key_pressed_time: f64,
}

ProgramState :: union {
	MainMenuState,
	IntroCutsceneState,
	GameplayState,
	GameLoseState,
	GameWinState,
}

StateTransition :: enum {
	NoTransition,
	MainMenuToIntro,
	IntroToGameplay,
	GameplayToGameLose,
	GameplayToGameWin,
	GameLoseToMainMenu,
	GameWinToMainMenu,
}

TEXT_LOOK_FOR_DEVICE :: "Press SPACE to look for MIDI input devices\nOr press ENTER to play with keyboard"

start_main_menu :: proc(state: ^MainMenuState) {
	state.device_info_text = strings.clone(TEXT_LOOK_FOR_DEVICE)

	menu_music := shared.resources.sounds["menu_music"]
	if !rl.IsAudioStreamPlaying(menu_music) {
		rl.PlayAudioStream(menu_music)
	}
}

update_main_menu :: proc(state: ^MainMenuState) {
	if rl.IsKeyPressed(.SPACE) {
		if shared.detected_device_id == -1 {
			if try_init_midi_device() {
				device_info := midi.GetDeviceInfo(shared.detected_device_id)
				delete(state.device_info_text)
				state.device_info_text = fmt.aprintf(
					"MIDI input device detected: %s\nPress SPACE to disconnect",
					device_info.name,
				)
			} else {
				shared.control_type = .None
				delete(state.device_info_text)
				state.device_info_text = strings.clone(
					"No MIDI input devices found\nPress SPACE to try again or press ENTER to play with keyboard",
				)
			}
		} else {
			deinit_midi_device()
			delete(state.device_info_text)
			state.device_info_text = strings.clone(TEXT_LOOK_FOR_DEVICE)
		}
	} else if rl.IsKeyPressed(.ENTER) {
		if shared.control_type == .None {
			shared.control_type = .Keyboard
			delete(state.device_info_text)
			state.device_info_text = strings.clone(
				"Playing with keyboard controls\nPress SPACE to switch to MIDI",
			)
		} else {
			// Start the game
			shared.next_transition = .MainMenuToIntro
		}

	}
}

render_main_menu :: proc(state: ^MainMenuState) {
	//rl.ClearBackground(rl.MAROON)
	rl.DrawTexturePro(
		shared.resources.images["title"],
		rl.Rectangle{0, 0, 1600, 900},
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Vector2{0, 0},
		0,
		rl.WHITE,
	)

	draw_sprite("game_title", {800, 200}, scale = 0.75)

	draw_text_centered(state.device_info_text, {800, 450}, color = rl.MAROON)
	if shared.control_type == .Keyboard ||
	   (shared.control_type == .Midi && shared.detected_device_id > -1) {
		draw_text_centered("Press ENTER to start the game", {800, 800}, color = rl.BLACK)
	}
}

exit_main_menu :: proc(state: ^MainMenuState) {
	delete(state.device_info_text)
}

INTRO_TEXTS := [?]string {
	"After a serpent's venomous bite killed his wife, the bard\nOrpheus descended into the lightless realm of Hades to revive her.",
	"He used the power of his music to overcome the terrors of\nthe Underworld and reached the throne of the dead to plead for her soul.",
	"Moved by the melody, Hades granted him a single chance to\nlead Eurydice back to the living world.",
	"As he climbs back to the surface, Eurydice will follow\nhis path, singing their song.",
	"But there was a catch: Orpheus must not look back at Eurydice\nuntil they both reach the surface, or she will be lost to him forever.",
}

INTRO_DURATIONS := [?]f64{10, 9.5, 7.5, 6.5, 10}

start_intro_cutscene :: proc(state: ^IntroCutsceneState) {
	state.previous_timestamp = rl.GetTime()
	state.current_text_index = 0

	total_duration: f64 = 0
	for i in 0 ..< len(INTRO_DURATIONS) {
		total_duration += INTRO_DURATIONS[i]
		schedule_transition(rl.GetTime() + total_duration - 0.5, 1)
	}

	rl.PlayAudioStream(shared.resources.sounds["story_intro"])
}

update_intro_cutscene :: proc(state: ^IntroCutsceneState) {
	if rl.GetTime() - state.previous_timestamp > INTRO_DURATIONS[state.current_text_index] {
		state.previous_timestamp = rl.GetTime()
		state.current_text_index += 1

		if state.current_text_index >= len(INTRO_TEXTS) {
			shared.next_transition = .IntroToGameplay
			state.current_text_index = 0
		}
	}

	if rl.IsKeyPressed(.ENTER) {
		shared.next_transition = .IntroToGameplay
		clear(&shared.fade_transitions)
		rl.StopAudioStream(shared.resources.sounds["story_intro"])
	} else if rl.GetKeyPressed() != .KEY_NULL {
		state.last_key_pressed_timestamp = rl.GetTime()
	}
}

cutscene_press_enter_popup :: proc(key_press_time: f64) {
	if rl.GetTime() - key_press_time < 2 {
		draw_text_centered(
			"Press ENTER to skip",
			{800, 850},
			font_size = 48,
			color = {180, 180, 180, u8(min((2 - rl.GetTime() + key_press_time) * 150, 255))},
		)
	}
}

render_intro_cutscene :: proc(state: ^IntroCutsceneState) {
	//rl.ClearBackground(rl.BLUE)
	rl.DrawTexturePro(
		shared.resources.images[fmt.aprintf("intro%d", state.current_text_index, allocator = context.temp_allocator)],
		rl.Rectangle{0, 0, 1600, 900},
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Vector2{0, 0},
		0,
		rl.WHITE,
	)

	draw_text_centered(INTRO_TEXTS[state.current_text_index], {800, 700}, 56, 1, rl.WHITE)

	cutscene_press_enter_popup(state.last_key_pressed_timestamp)
}

exit_intro_cutscene :: proc(state: ^IntroCutsceneState) {

}

start_gameplay :: proc(state: ^GameplayState) {
	notes_start_time := rl.GetTime() + 10 // Give the players 10 seconds to prepare before the notes start coming in
	state.start_time = rl.GetTime()

	state.recieved_events = make([dynamic]GameplayInputEvent, 0)
	state.expected_events = make([dynamic]GameplayInputEvent, 0)
	state.actor1_last_pose_timestamp = rl.GetTime()
	state.actor2_last_pose_timestamp = rl.GetTime()

	state.remaining_lives = 20
	state.gameplay_active = true

	rl.StopAudioStream(shared.resources.sounds["menu_music"])
	rl.PlayAudioStream(shared.resources.sounds["bg_guitar"])

	note_data_eu, err_eu := json.parse(#load("eurydice.json"))
	if err_eu != .None do fmt.panicf("Failed to parse eurydice.json: %v", err_eu)
	note_data_or, err_or := json.parse(#load("orpheus.json"))
	if err_or != .None do fmt.panicf("Failed to parse orpheus.json: %v", err_or)

	note_array_eu, ok_eu2 := note_data_eu.(json.Object)["notes"].(json.Array)
	note_array_or, ok_or2 := note_data_or.(json.Object)["notes"].(json.Array)

	/* fmt.printf("Eurydice parsed as %v", note_array_eu[:]) */

	/* assert(ok_eu2, "eurydice.json does not contain a valid 'notes' array")
	assert(ok_or2, "orpheus.json does not contain a valid 'notes' array") */

	for n, i in note_array_eu {
		note_obj, ok := n.(json.Object)
		assert(ok, fmt.aprintf("Invalid note object in eurydice.json at index %d", i))

		timestamp := note_obj["time"].(json.Float) + notes_start_time
		note := u8(note_obj["midi"].(json.Float))

		push_event_sorted(
			&state.expected_events,
			GameplayInputEvent{timestamp = timestamp, input = gameplay_input_from_note(note)},
		)
	}

	for n, i in note_array_or {
		note_obj, ok := n.(json.Object)
		assert(ok, fmt.aprintf("Invalid note object in orpheus.json at index %d", i))

		timestamp := note_obj["time"].(json.Float) + notes_start_time
		note := u8(note_obj["midi"].(json.Float))

		push_event_sorted(
			&state.expected_events,
			GameplayInputEvent{timestamp = timestamp, input = gameplay_input_from_note(note)},
		)
	}
}

ACTOR1_POS :: rl.Vector2{1400, 700}
ACTOR2_POS :: rl.Vector2{200, 700}
BACKGROUND_SCROLL_SPEED :: 172
WRAITH_BASE_HEIGHT :: 500
get_scale_line_from_input :: proc(input: GameplayInput) -> f32 {
	return rl.Lerp(100, 1500, f32(INPUT_MIDI_MAP[input] - 43) / 41)
}

get_wraith_pos_from_event :: proc(event: GameplayInputEvent) -> rl.Vector2 {
	return {
		get_scale_line_from_input(event.input),
		math.tanh(f32(rl.GetTime() - event.timestamp) / 3) * 600 + WRAITH_BASE_HEIGHT,
	}
}

apply_pitch :: proc(base, target: u8) -> f32 {
	diff := f32(target) - f32(base)
	return math.pow(2.0, diff / 12.0)
}

decrease_lives :: proc(state: ^GameplayState) {
	state.remaining_lives -= 1
	if state.remaining_lives <= 0 {
		// end game
		state.gameplay_active = false
		state.gameplay_end_timestamp = rl.GetTime()
		schedule_transition(rl.GetTime() + 2, 2)

		rl.StopAudioStream(shared.resources.sounds["bg_guitar"])
		rl.PlayAudioStream(shared.resources.sounds["lava_pillar"])
	}
}

update_gameplay :: proc(state: ^GameplayState) {
	// update particles
	particles_to_destroy := make([dynamic]int)
	defer delete(particles_to_destroy)

	for &particle, i in state.particles {
		particle.pos += particle.vel * rl.GetFrameTime()
		particle.rotation += particle.rotate_speed * rl.GetFrameTime()
		particle.remaining_life -= rl.GetFrameTime()
		particle.vel *= math.exp(rl.GetFrameTime() * -particle.damping)
		particle.rotate_speed *= math.exp(rl.GetFrameTime() * -particle.damping)

		if particle.remaining_life <= 0 do append(&particles_to_destroy, i)
	}

	#reverse for victim_index in particles_to_destroy {
		unordered_remove(&state.particles, victim_index)
	}

	// skip gameplay logic on lose
	if !state.gameplay_active {
		if rl.GetTime() - state.gameplay_end_timestamp >= 3 {
			shared.next_transition = .GameplayToGameWin if state.song_completed else .GameplayToGameLose
		}
		return
	}

	state.background_position += rl.GetFrameTime() * BACKGROUND_SCROLL_SPEED

	// check win condition
	if rl.GetTime() - state.start_time > 188.75 {	// 188.75 seconds thats a sweet ground where the music ends and the surface is on the left
		state.gameplay_active = false
		state.song_completed = true
		state.gameplay_end_timestamp = rl.GetTime()
		state.actor1_pose_index = 0
		state.actor2_pose_index = 0
		state.actor1_last_pose_timestamp = rl.GetTime()
		state.actor2_last_pose_timestamp = rl.GetTime()
		state.background_position = min(math.mod(state.background_position, 1600), 690 * BACKGROUND_SIZE)

		schedule_transition(rl.GetTime() + 2, 2)
	}

	// poll events
	if shared.control_type == .Midi {
		push_midi_events_to_array(&state.recieved_events)
	} else if shared.control_type == .Keyboard {
		push_keyboard_events_to_array(&state.recieved_events)
	}

	actor1_hit_note := INVALID_GAMEPLAY_INPUT
	actor2_hit_note := INVALID_GAMEPLAY_INPUT

	wraith_deaths := make([dynamic]rl.Vector2)
	defer delete(wraith_deaths)

	// remove missed keys
	ALLOWED_DELAY :: f64(0.2)
	for len(state.expected_events) > 0 &&
	    state.expected_events[0].timestamp + ALLOWED_DELAY < rl.GetTime() {
		fmt.printfln("Missed input with timestamp %.2f", state.expected_events[0].timestamp)
		ordered_remove(&state.expected_events, 0)

		decrease_lives(state)
	}

	// handle recieved inputs
	for len(state.recieved_events) > 0 {
		input_event := state.recieved_events[0]
		hit_once := false

		for event, i in state.expected_events {
			if event.timestamp > input_event.timestamp + ALLOWED_DELAY {
				// no need to check further, the rest of the notes are too far in the future
				break
			}

			if event.input == input_event.input &&
			   abs(event.timestamp - input_event.timestamp) < ALLOWED_DELAY {
				// hit a correct note
				fmt.printfln("Hit input with timestamp %.2f", event.timestamp)
				ordered_remove(&state.expected_events, i)
				append(&wraith_deaths, get_wraith_pos_from_event(event))
				hit_once = true

				// play correct note sound
				if input_event.input & 0x10 == 0 {
					sound := shared.resources.sounds["voice_c5"]
					note := input_event.input & 0xF
					rl.SetAudioStreamPitch(sound, apply_pitch(72, ACTOR_ONE_KEYBINDS[note].note))
					rl.PlayAudioStream(sound)
				} else {
					sound := shared.resources.sounds["lyre_c3"]
					note := input_event.input & 0xF
					rl.SetAudioStreamPitch(sound, apply_pitch(48, ACTOR_TWO_KEYBINDS[note].note))
					rl.PlayAudioStream(sound)
				}

				break
			}
		}

		// actor animation trigger
		if input_event.input & 0x10 == 0 do actor1_hit_note = input_event.input
		else do actor2_hit_note = input_event.input

		tutorial_on := (rl.GetTime() - state.start_time <= 8.5)

		if !hit_once {
			// no correct hits
			fmt.printfln("Unmatched input received with timestamp %.2f", input_event.timestamp)

			// play incorrect note sound
			if input_event.input & 0x10 == 0 {
				sound := shared.resources.sounds["voice_wrong" if !tutorial_on else "voice_c5"]
				rl.SetAudioStreamPitch(sound, f32(rl.GetRandomValue(7, 14)) * 0.1)
				rl.PlayAudioStream(sound)
			} else {
				sound := shared.resources.sounds["lyre_wrong" if !tutorial_on else "lyre_c3"]
				rl.SetAudioStreamPitch(sound, f32(rl.GetRandomValue(7, 14)) * 0.1)
				rl.PlayAudioStream(sound)
			}

			if !tutorial_on do decrease_lives(state)
		}

		// for both cases, the recieved event is consumed
		ordered_remove(&state.recieved_events, 0)

		if !state.gameplay_active do return // early return on lose
	}

	// actor sing animation trigger
	note_particles := [?]string{"note0", "note1", "note2"}
	if actor1_hit_note != INVALID_GAMEPLAY_INPUT {
		state.actor1_last_pose_timestamp = rl.GetTime()
		if state.actor1_pose_index >= 4 {
			state.actor1_pose_index = 9 - state.actor1_pose_index
		} else {
			state.actor1_pose_index = rl.GetRandomValue(4, 5)
		}

		// emit note particle
		append(
			&state.particles,
			Particle {
				name = note_particles[rl.GetRandomValue(0, 2)],
				pos = rl.Vector2{get_scale_line_from_input(actor1_hit_note), 500} +
				{f32(rl.GetRandomValue(-15, 15)), f32(rl.GetRandomValue(-15, 15))},
				vel = {f32(rl.GetRandomValue(-30, 30)), f32(rl.GetRandomValue(-30, -150))},
				size = 0.4,
				remaining_life = 3,
				damping = 0.2,
			},
		)
	}
	if actor2_hit_note != INVALID_GAMEPLAY_INPUT {
		state.actor2_last_pose_timestamp = rl.GetTime()
		if state.actor2_pose_index >= 4 {
			state.actor2_pose_index = 9 - state.actor2_pose_index
		} else {
			state.actor2_pose_index = rl.GetRandomValue(4, 5)
		}

		// emit note particle
		append(
			&state.particles,
			Particle {
				name = note_particles[rl.GetRandomValue(0, 2)],
				pos = rl.Vector2{get_scale_line_from_input(actor2_hit_note), 500} +
				{f32(rl.GetRandomValue(-15, 15)), f32(rl.GetRandomValue(-15, 15))},
				vel = {f32(rl.GetRandomValue(-30, 30)), f32(rl.GetRandomValue(-30, -150))},
				size = 0.4,
				remaining_life = 3,
				damping = 0.2,
			},
		)
	}

	// actor animation update
	ACTOR_ANIMATION_TICK :: 0.2
	if rl.GetTime() - state.actor1_last_pose_timestamp >= ACTOR_ANIMATION_TICK {
		if state.actor1_pose_index < 3 {
			state.actor1_pose_index += 1
		} else {
			state.actor1_pose_index = 0
		}
		state.actor1_last_pose_timestamp = rl.GetTime()
	}
	if rl.GetTime() - state.actor2_last_pose_timestamp >= ACTOR_ANIMATION_TICK {
		if state.actor2_pose_index < 3 {
			state.actor2_pose_index += 1
		} else {
			state.actor2_pose_index = 0
		}
		state.actor2_last_pose_timestamp = rl.GetTime()
	}

	// emit wraith death particles
	for death_pos in wraith_deaths {
		for i in 0 ..< 12 {
			append(
				&state.particles,
				Particle {
					name = "wraith_smoke",
					pos = death_pos +
					{f32(rl.GetRandomValue(-15, 15)), f32(rl.GetRandomValue(-15, 15))},
					vel = {f32(rl.GetRandomValue(-30, 30)), f32(rl.GetRandomValue(-30, 30))},
					size = 0.1,
					remaining_life = 2,
					damping = 0.3,
					rotate_speed = 90,
				},
			)
		}
	}

	if len(wraith_deaths) > 0 {
		rl.PlayAudioStream(shared.resources.sounds["wraith_die"])
	}
}

BACKGROUND_SIZE :: 1600.0/2304.0
render_gameplay :: proc(state: ^GameplayState) {
	rl.ClearBackground(rl.BLACK)
	draw_sprite(
		"background",
		{math.mod(state.background_position, 1600) + 1600, 450},
		origin = {1, 0.5},
		scale = BACKGROUND_SIZE
	)
	draw_surface :=
		rl.GetTime() - state.start_time > 185 &&
		math.mod(state.background_position, 1600) < 696*BACKGROUND_SIZE
	draw_sprite(
		"background" if !draw_surface else "background_surface",
		{math.mod(state.background_position, 1600), 450},
		origin = {1, 0.5},
		scale = BACKGROUND_SIZE
	)

	// scale lines
	if state.gameplay_active {
		for key, val in INPUT_MIDI_MAP {
			line_pos := rl.Vector2{rl.Lerp(100, 1500, f32(val - 43) / 41), 0}
			line_color := rl.SKYBLUE if is_input_minor_key(key) else rl.WHITE
			draw_sprite("scale_line", line_pos, origin = {0.5, 0}, scale = 0.8, color = line_color)
		}

		rl.DrawLineV(
			world_to_screen({0, WRAITH_BASE_HEIGHT}),
			world_to_screen({1600, WRAITH_BASE_HEIGHT}),
			{200, 200, 0, 100},
		)
	}

	// wraiths
	for event in state.expected_events {
		if event.input != INVALID_GAMEPLAY_INPUT {
			color := rl.SKYBLUE
			if (event.input & 0x10) == 0 do color = rl.GREEN

			wraith_position := get_wraith_pos_from_event(event)
			wraith_color := rl.SKYBLUE if is_input_minor_key(event.input) else rl.WHITE
			if wraith_position.y > WRAITH_BASE_HEIGHT {
				wraith_color.a = 255 - u8(min(255, 11 * (wraith_position.y - WRAITH_BASE_HEIGHT)))
			}

			draw_sprite(
				fmt.aprintf("wraith%d", (i32(wraith_position.y / 10) % 5)),
				wraith_position,
				origin = {0.5, 0.7},
				scale = 0.2,
				color = wraith_color,
			)

			if state.gameplay_active {
				note_name: string
				if shared.control_type == .Keyboard do note_name = key_str_from_gameplay_input(event.input)
				else do note_name = note_name_from_gameplay_input(event.input)
				draw_text_centered(note_name, wraith_position, 36, 1, rl.BLACK)
			}
		}
	}

	// orpheus and eurydice
	if state.gameplay_active || state.song_completed {
		// walking
		draw_sprite(
			fmt.aprintf("eurydice%d", state.actor1_pose_index, allocator = context.temp_allocator),
			ACTOR1_POS,
			scale = {1, 1},
		)

		draw_sprite(
			fmt.aprintf("orpheus%d", state.actor2_pose_index, allocator = context.temp_allocator),
			ACTOR2_POS,
			scale = {1, 1},
		)
	} else {
		// pillar of lava
		draw_sprite(
			"lava_pillar",
			ACTOR1_POS + {0, 300},
			origin = {0.5, 1},
			scale = (f32(math.sqrt(rl.GetTime() - state.gameplay_end_timestamp)) * 0.5 + 1),
		)

		// eurydice dies
		draw_sprite("eurydice_lose", ACTOR1_POS, scale = {1, 1})

		draw_sprite("orpheus_lose", ACTOR2_POS, scale = {1, 1})

	}

	// particles
	for particle in state.particles {
		draw_sprite(
			particle.name,
			particle.pos,
			rotation = particle.rotation,
			scale = particle.size,
			color = {255, 255, 255, u8(min(i32(particle.remaining_life * 500), 255))},
		)
	}

	// remaining lives
	if state.gameplay_active {
		for i in 0 ..< 2 {
			for j in 0 ..< 10 {
				sprite_name := "live1"
				if i8(i * 10 + j) < state.remaining_lives {
					sprite_name = "live0"
				}
				draw_sprite(sprite_name, {760 + 80 * f32(i), 810 - 80 * f32(j)}, scale = 0.3)
			}
		}
	}

	// hand placement tutorial
	if rl.GetTime() - state.start_time < 8 && shared.control_type == .Midi {
		draw_sprite("piano_actor0", {1252, 500}, {0.5, 0}, scale = 0.8)
		draw_sprite("piano_actor1", {303, 500}, {0.5, 0}, scale = 0.8)
		draw_text_centered("Place your fingers accordingly", {800, 800})
	}
}

exit_gameplay :: proc(state: ^GameplayState) {
	delete(state.recieved_events)
	delete(state.expected_events)
	delete(state.particles)

	menu_music := shared.resources.sounds["menu_music"]
	if !rl.IsAudioStreamPlaying(menu_music) {
		rl.PlayAudioStream(menu_music)
	}
}

start_game_lose :: proc(state: ^GameLoseState) {
	state.start_time = rl.GetTime()
	rl.PlayAudioStream(shared.resources.sounds["story_lose"])
	schedule_transition(rl.GetTime() + 14.5, 1)
}

update_game_lose :: proc(state: ^GameLoseState) {
	if rl.IsKeyPressed(.ENTER) || (rl.GetTime() - state.start_time) > 15 {
		shared.next_transition = .GameLoseToMainMenu
		rl.StopAudioStream(shared.resources.sounds["story_lose"])
	} else if rl.GetKeyPressed() != .KEY_NULL {
		state.last_key_pressed_time = rl.GetTime()
	}
}

render_game_lose :: proc(state: ^GameLoseState) {
	//rl.ClearBackground(rl.GOLD)
	rl.DrawTexturePro(
		shared.resources.images["lose"],
		rl.Rectangle{0, 0, 1600, 900},
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Vector2{0, 0},
		0,
		rl.WHITE,
	)

	draw_text_centered(
		"Unable to silence the suspicion that a spectral mimic was imitating her voice,\nOrpheus turned his head and watched as Eurydice dissolved into a cloud of grey ash.",
		{800, 700},
		font_size = 56,
	)

	cutscene_press_enter_popup(state.last_key_pressed_time)
}

start_game_win :: proc(state: ^GameWinState) {
	state.start_time = rl.GetTime()
	rl.PlayAudioStream(shared.resources.sounds["story_win"])
	schedule_transition(rl.GetTime() + 14.5, 1)
}

update_game_win :: proc(state: ^GameWinState) {
	if rl.IsKeyPressed(.ENTER) || (rl.GetTime() - state.start_time) > 15 {
		shared.next_transition = .GameWinToMainMenu
		rl.StopAudioStream(shared.resources.sounds["story_win"])
	} else if rl.GetKeyPressed() != .KEY_NULL {
		state.last_key_pressed_time = rl.GetTime()
	}
}

render_game_win :: proc(state: ^GameWinState) {
	rl.DrawTexturePro(
		shared.resources.images["win"],
		rl.Rectangle{0, 0, 1600, 900},
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Vector2{0, 0},
		0,
		rl.WHITE,
	)

	draw_text_centered(
		"Upon crossing the threshold into the sun's warmth together, they returned\nto the world of men and remained inseparable until the end of their days.",
		{800, 700},
		font_size = 56,
	)

	cutscene_press_enter_popup(state.last_key_pressed_time)

}

main :: proc() {

	rl.InitWindow(1600, 900, "Good Riddance")
	defer rl.CloseWindow()

	rl.InitAudioDevice()
	defer rl.CloseAudioDevice()

	rl.SetWindowState({.WINDOW_RESIZABLE})

	{
		font_data := #load("dalek.ttf")
		shared.resources.font = rl.LoadFontFromMemory(
			".ttf",
			&font_data[0],
			i32(len(font_data)),
			64,
			nil,
			0,
		)
		rl.SetTextureFilter(shared.resources.font.texture, .TRILINEAR)
	}

	load_textures()
	load_sounds()

	shared.program_state = MainMenuState{}
	start_main_menu(&shared.program_state.(MainMenuState))

	for !rl.WindowShouldClose() {
		if rl.IsKeyPressed(.F11) {
			rl.SetWindowState({.BORDERLESS_WINDOWED_MODE})
		}

		calculate_world_to_screen()

		black_overlay_alpha := u8(0)
		if len(shared.fade_transitions) > 0 {
			t := rl.GetTime()
			fade := shared.fade_transitions[0]
			if fade.transition_end_time <= t {
				ordered_remove(&shared.fade_transitions, 0)
			} else if fade.transition_start_time < t {
				progress :=
					(t - fade.transition_start_time) /
					(fade.transition_end_time - fade.transition_start_time)
				black_overlay_alpha = u8(math.sin(math.PI * progress) * 255)
			}
		}

		switch &state in shared.program_state {
		case MainMenuState:
			update_main_menu(&state)
		case IntroCutsceneState:
			update_intro_cutscene(&state)
		case GameplayState:
			update_gameplay(&state)
		case GameLoseState:
			update_game_lose(&state)
		case GameWinState:
			update_game_win(&state)
		}

		rl.BeginDrawing()
		switch &state in shared.program_state {
		case MainMenuState:
			render_main_menu(&state)
		case IntroCutsceneState:
			render_intro_cutscene(&state)
		case GameplayState:
			render_gameplay(&state)
		case GameLoseState:
			render_game_lose(&state)
		case GameWinState:
			render_game_win(&state)
		}
		rl.DrawRectangle(
			0,
			0,
			rl.GetScreenWidth(),
			rl.GetScreenHeight(),
			{0, 0, 0, black_overlay_alpha},
		)
		rl.EndDrawing()

		switch shared.next_transition {
		case .NoTransition: // Do nothing
		case .MainMenuToIntro:
			exit_main_menu(&shared.program_state.(MainMenuState))
			shared.program_state = IntroCutsceneState{}
			start_intro_cutscene(&shared.program_state.(IntroCutsceneState))
		case .IntroToGameplay:
			exit_intro_cutscene(&shared.program_state.(IntroCutsceneState))
			shared.program_state = GameplayState{}
			start_gameplay(&shared.program_state.(GameplayState))
		case .GameplayToGameLose:
			exit_gameplay(&shared.program_state.(GameplayState))
			shared.program_state = GameLoseState{}
			start_game_lose(&shared.program_state.(GameLoseState))
		case .GameplayToGameWin:
			exit_gameplay(&shared.program_state.(GameplayState))
			shared.program_state = GameWinState{}
			start_game_win(&shared.program_state.(GameWinState))
		case .GameLoseToMainMenu:
			shared.program_state = MainMenuState{}
			start_main_menu(&shared.program_state.(MainMenuState))
		case .GameWinToMainMenu:
			shared.program_state = MainMenuState{}
			start_main_menu(&shared.program_state.(MainMenuState))
		}
		shared.next_transition = .NoTransition

		free_all(context.temp_allocator)
	}
}
