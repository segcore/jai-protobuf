#import,dir "..";

DEBUG_MEMORY :: true;
DEBUG_LAYOUT :: false;

KB :: 1024;
MB :: 1024 * KB;
GB :: 1024 * MB;
MAX_FILE_SIZE :: 100*MB;

UI_SCALE_MIN :: 0.5;
UI_SCALE_MAX :: 4.0;

FOOTER_BASE_PX :: 24;

PROJECT_FILE :: "explorer.pex";
TIP_FAIL :: "Failed to decode";

DEFAULT_INCLUDES :: string.["", "/usr/include"];
BROWSE_ITEM :: "<select file>";

FileType :: enum {
    AUTO;
    PROTO;
    BYTES;
}

FileData :: struct {
    file_path: string;
    bytes: []u8;
}

FileProto :: struct {
    file_path: string;  // File path this came from
    primary: ProtoFile; // The parsed file as loaded directly (no imports)
    set: ProtoFileSet;  // The processed set of proto files (after imports)
}

current_theme: s32 = xx Default_Themes.Default;
theme: Overall_Theme;  // This gets filled out by calling the Theme_Proc for current_theme.
THEME_NAMES : [THEME_COUNT] string : .[
    "Default",
    "Grayscale",
    "Bentonite",
    "Nimbus",
    "Blood Vampire",
    "Freddie Freeloader",
    "HIGH CONTRAST"
];


TextStatus :: enum {
    NORMAL;
    GOOD;
    BAD;
    VERBOSE;
}

my_window: Window_Type;
window_width  : s32 = 1920;
window_height : s32 = 1080;

current_time: float64;
last_time: float64;
ui_scale: float = 1.0;
next_ui_scale: float = 1.0;
working_ui_scale: float = 1.0;


list_binary: [..]FileData;
list_proto: [..]FileProto;
search_directories: [..]string;
saved_tooltips: [..]Rect;
colour_index := 0;

selected_binary_int: s32;
selected_proto_int: s32;
selected_proto_definition_int: s32;
modified_project: bool;

main :: () {
    context.print_style.default_format_struct.use_long_form_if_more_than_this_many_members = 0;
    context.print_style.default_format_struct.use_newlines_if_long_form = true;
    #if DEBUG_MEMORY {
        UA :: #import "Unmapping_Allocator";
        context.allocator = UA.get_unmapping_allocator();
    }

    array_add(*search_directories, ..DEFAULT_INCLUDES);

    #if OS == .WINDOWS {
        Windows :: #import "Windows";
        Windows.SetProcessDPIAware();

        // Windows is very bad at thread-switching by default unless you do this. Sad.
        Windows.timeBeginPeriod(1);
    }

    #if OS != .ANDROID {
        path := path_strip_filename(get_path_of_running_executable());
        set_working_directory(path);
    }

    WANTED_MSAA :: 8;
    my_window = create_window(window_width, window_height, "Protobuf Explorer", wanted_msaa = WANTED_MSAA);
    msaa := Simp.prepare_window(my_window, wanted_msaa = WANTED_MSAA);
    log("Wanted MSAA: %\nChosen MSAA: %", WANTED_MSAA, msaa);

    #if OS == .WINDOWS {
        Windows.DragAcceptFiles(my_window, cast(Windows.BOOL) true);
    } else #if OS == .LINUX {
        X11 :: #import "X11";
        typelist := string.["url/url", "text/uri-list", "text/plain", "application/octet-stream"];
        X11.enable_drag_and_drop(my_window, typelist);
    } else #if OS == .MACOS {
        #import "Objective_C";
        #import "Objective_C/AppKit";
        types := NSArray(NSPasteboardType).arrayWithObject(NSPasteboardTypeFileURL);
        NSView.registerForDraggedTypes(my_window, types);
    }


    // Actual render size in pixels can be different from the window dimensions we specified above (for example on high-resolution displays on macOS/iOS).
    window_width, window_height = Simp.get_render_dimensions(my_window);

    load_project(PROJECT_FILE);

    Simp.set_render_target(my_window, .LEFT_HANDED);
    init_fonts();
    ui_init();

    quit := false;
    while !quit {
        current_time = seconds_since_init();
        dt := cast(float)(current_time - last_time);
        Clamp(*dt, 0, 0.1);
        last_time = current_time;

        Input.update_window_events();

        for Input.get_window_resizes() {
            Simp.update_window(it.window);  // Simp will do nothing if it doesn't care about this window.

            if it.window == my_window {
                window_width  = it.width;
                window_height = it.height;
            }
        }

        for event: Input.events_this_frame {
            if event.type == .QUIT then quit = true;

            getrect_handle_event(event);

            if event.type == {

              case .KEYBOARD;
                if event.key_pressed && event.key_code == .ESCAPE {
                    active_widget_deactivate_all();
                }
                if event.key_pressed && event.key_code == #char "-" {
                    quit = true;
                }

              case .DRAG_AND_DROP_FILES;
                for event.files input_file(it);
            }
        }

        draw_one_frame();

        if next_ui_scale != ui_scale {
            ui_scale = next_ui_scale;
            init_fonts();
        }
        if modified_project {
            save_project(PROJECT_FILE);
            modified_project = false;
        }
        sleep_milliseconds(10);
        reset_temporary_storage();
        colour_index = 0;
        saved_tooltips.count = 0;
    }
}

padx :: () -> float { return 8 * ui_scale; }
pady :: () -> float { return 4 * ui_scale; }

draw_one_frame :: () {
    theme_proc := default_theme_procs[current_theme];
    theme = theme_proc();
    theme.font = my_font;
    theme.label_theme.font = my_font;
    theme.slider_theme.spinbox_button_width = 0.6;
    set_default_theme(theme);
    colour_index = 0;

    w, h: float;

    bg_col := theme.background_color;
    Simp.clear_render_target(bg_col.x, bg_col.y, bg_col.z, 1);

    x, y, width, height := get_dimensions(my_window, true);
    ui_per_frame_update(my_window, width, height, current_time);

    r: Rect;

    // Draw the title
    label_height := my_font.character_height*1.5;
    r = get_rect(0, 0, xx window_width, label_height);
    label(r, "Protobuf Explorer", *theme.label_theme);
    r.y += r.h + pady();

    remaining_space := get_rect(0, r.y, xx window_width, window_height - r.y);
    remaining_space=, request_input_files: = draw_file_selection(remaining_space);

    bottom_row_height_padded := ui_scale * FOOTER_BASE_PX + pady()*2;
    bounds_footer := get_rect(0, window_height - bottom_row_height_padded, xx window_width, bottom_row_height_padded);

    bounds_decode: Rect;
    bounds_decode = get_rect(padx(), remaining_space.y, window_width - 2*padx(), window_height - bottom_row_height_padded - r.y);
    draw_decode(bounds_decode);
    draw_footer(bounds_footer);
    draw_tooltip();

    if request_input_files {
        files := select_files();
        for file : files {
            input_file(file);
        }
    }

    // ----- end
    draw_popups();
    Simp.immediate_flush();
    Simp.swap_buffers(my_window);
}


draw_file_selection :: (max_bounds: Rect) -> remaining: Rect, requested_input: bool {
    requested_input_files := false;
    //// Select a binary file to load (or drag and drop it instead)
    // label
    r := max_bounds;
    w, h: float;

    r.x = max_bounds.x + padx();
    w = xx Simp.prepare_text(my_font, "Protobuf binary file");
    r = get_rect(r.x, r.y, w, xx my_font.character_height);
    label_from_prepared_text(r, my_font, *theme.label_theme);

    // dropdown
    dropdown_choices: [..]string;
    dropdown_choices.allocator = temp;

    // Select a protobuf bytes buffer
    r.x += r.w + padx();
    r.w = window_width - r.x - padx();
    r = expand_y(r, 0.1*my_font.character_height);
    dropdown_choices.count = 0;
    array_add(*dropdown_choices, BROWSE_ITEM);
    for list_binary array_add(*dropdown_choices, it.file_path);
    changed, state := dropdown(r, array_copy(dropdown_choices,, temp), *selected_binary_int);
    modified_project ||= changed;
    if (changed && state.original_value == 0) || (state.open && dropdown_choices.count == 1) {
        requested_input_files = true;
    }
    r.y += r.h + pady();
    ////

    //// Select a .proto file to load (or drag and drop it instead)
    // label
    r.x = max_bounds.x + padx();
    w = xx Simp.prepare_text(my_font, "Decoder .proto file");
    r = get_rect(r.x, r.y, w, xx my_font.character_height);
    label_from_prepared_text(r, my_font, *theme.label_theme);

    // dropdown
    r.x += r.w + padx();
    r.w = window_width - r.x - padx();
    r = expand_y(r, 0.1*my_font.character_height);
    dropdown_choices.count = 0;
    array_add(*dropdown_choices, BROWSE_ITEM);
    for list_proto array_add(*dropdown_choices, it.file_path);
    changed, state = dropdown(r, array_copy(dropdown_choices,, temp), *selected_proto_int);
    modified_project ||= changed;
    if (changed && state.original_value == 0) || (state.open && dropdown_choices.count == 1) {
        requested_input_files = true;
    }
    r.y += r.h + pady();
    ////

    //// Select which message type of the proto file to use
    // label
    r.x = max_bounds.x + padx();
    w = xx Simp.prepare_text(my_font, "Message Type");
    r = get_rect(r.x, r.y, w, xx my_font.character_height);
    label_from_prepared_text(r, my_font, *theme.label_theme);

    // dropdown
    r.x += r.w + padx();
    r.w = window_width - r.x - padx();
    r = expand_y(r, 0.1*my_font.character_height);
    dropdown_choices.count = 0;
    selected_proto : *FileProto = get_selected_proto();
    if selected_proto {
        for definition: selected_proto.primary.definitions {
            if definition.kind == .MESSAGE {
                array_add(*dropdown_choices, definition.name);
            }
        }
    } else {
        array_add(*dropdown_choices, "-");
    }
    changed, state = dropdown(r, array_copy(dropdown_choices,, temp), *selected_proto_definition_int);
    modified_project ||= changed;
    r.y += r.h + pady();
    ////

    used_y := r.y - max_bounds.y;
    remaining_space := max_bounds;
    remaining_space.y += used_y;
    remaining_space.h -= used_y;
    return remaining_space, requested_input_files;
}


draw_tooltip :: () {
    tooltip := get_active_tooltip();
    if tooltip.text {
        r := saved_tooltips[tooltip.int_data];
        r.y += r.h;
        r.w = 1000;
        label_theme := theme.label_theme;
        label_theme.alignment_pad_ems = 0;
        label_theme.alignment = Text_Alignment.Left;
        label_theme.font = smol_font;
        r.w = xx Simp.prepare_text(smol_font, tooltip.text);
        if r.w + r.x + padx() > xx window_width {
            r.x = window_width - r.w - padx();
        }
        label_from_prepared_text(r, smol_font, *label_theme);
    }
}


draw_decode :: (bounds: Rect) {
    label_bounds := get_rect(bounds.x, bounds.y, bounds.w, xx my_font.character_height);
    binary: *FileData = get_selected_binary();
    if binary {
        // File title
        file_name := path_filename(binary.file_path);
        decode_title := tprint("% (% bytes)", file_name, binary.bytes.count);
        label(label_bounds, decode_title, *theme.label_theme);

        r := label_bounds;
        r.y += label_bounds.h + pady();

        label_theme := theme.label_theme;
        label_theme.font = smol_font;
        label_theme.alignment_pad_ems = 0;
        label_theme.alignment = Text_Alignment.Left;

        // Raw hex
        // label(r, to_hex(binary.bytes), *label_theme);
        // r.y += r.h;

        _, main_bounds := cut_top(bounds, label_bounds.h);
        resolve_stack: [..]*ProtoDefinition;
        resolve_stack.allocator = temp;
        decompose(binary.bytes, main_bounds, *get_selected_proto().primary, *resolve_stack, get_selected_definition());
    }
}


draw_footer :: (bounds: Rect) {
    // Select zoom
    w := ui_scale * 120;
    h := ui_scale * FOOTER_BASE_PX;
    r := get_rect(window_width - w - padx(), window_height - h - pady(), w, h);
    _, entered := slider(r, *working_ui_scale, UI_SCALE_MIN, UI_SCALE_MAX, 0.05, *theme.slider_theme, "Zoom ");
    if entered {
        next_ui_scale = working_ui_scale;
        modified_project = true;
    }

    // Select a theme
    w = ui_scale * 120;
    r.x -= padx() + w;
    r = get_rect(r.x, r.y, w, h);
    _, entered = slider(r, *current_theme, 0, THEME_COUNT-1, 1, *theme.slider_theme, "Theme ");
    if entered {
        modified_project = true;
    }
}


draw_hex :: (bytes: []u8, location: Rect) -> Rect {
    text := to_hex(bytes);
    return draw_text(text, location, background=next_colour());
}

draw_text :: (text: string, location: Rect, status := TextStatus.NORMAL, background := Vector4.{}) -> used: Rect {
    width := Simp.prepare_text(smol_font, text);

    used := location;
    used.w = xx width;
    used.h = xx smol_font.character_height;

    if background.w != 0 {
        rect_position := used;
        rect_position.x -= smol_font.em_width * 0.1;
        rounded_rectangle(rect_position, theme.button_theme.rectangle_shape, background, theme.button_theme.frame_color);
    }

    theme_override := theme.label_theme;
    theme_override.alignment = .Center;
    if #complete status == {
        case .NORMAL;
        case .GOOD;
            theme_override.text_color = lerp(theme_override.text_color, Vector4.{1.0, 1.0, 0.0, 0.0}, 0.1);
        case .BAD;
            theme_override.text_color = lerp(theme_override.text_color, Vector4.{1.0, 0.0, 0.0, 1.0}, 0.5);
        case .VERBOSE;
            theme_override.text_color = lerp(theme_override.text_color, theme.background_color, 0.5);
    }
    label_from_prepared_text(used, smol_font, *theme_override, do_scissor=false);

    return used;
}

draw_tag :: (atom: ProtobufAtom, max_bounds: Rect, field: *ProtoField) -> used: Rect {
    used: Rect;
    total_used: Rect = get_rect(max_bounds.x, max_bounds.y, 0, 0);
    remaining := max_bounds;

    binary_wire_type := tprint("%", formatInt(atom.wire_type.(int), base=2, minimum_digits=3));
    binary_field_number := tprint("%", formatInt(atom.field_number, base=2, minimum_digits=(atom.tag_view.count*8-3)));

    used = draw_hex(atom.tag_view, remaining);
    total_used = bound(total_used, used);
    _, remaining = cut_top(remaining, used.h);

    used = draw_text(tprint("% | %", binary_field_number, binary_wire_type), remaining, .VERBOSE);
    total_used = bound(total_used, used);
    _, remaining = cut_top(remaining, used.h);

    used = draw_text(tprint("%: field %", binary_field_number, atom.field_number), remaining, .VERBOSE);
    total_used = bound(total_used, used);
    _, remaining = cut_top(remaining, used.h);

    used = draw_text(tprint("%: wire type: %", binary_wire_type, atom.wire_type), remaining, .VERBOSE);
    total_used = bound(total_used, used);
    _, remaining = cut_top(remaining, used.h);

    if field {
        field_wire_type := wire_type_for(field.type);
        type_match := field_wire_type == atom.wire_type || (atom.wire_type == .LEN && field.repeated);
        if !type_match {
            used = draw_text(tprint("*** Wire type mismatch. Expect % ***", field_wire_type), remaining, .BAD);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);
        }

        sb: String_Builder;
        append(*sb, "[");
        append(*sb, field.*,, temp);
        append(*sb, "]");

        used = draw_text(builder_to_string(*sb), remaining, .GOOD);
        total_used = bound(total_used, used);
        _, remaining = cut_top(remaining, used.h);
    }

    return total_used;
}

draw_value :: (atom: ProtobufAtom, max_bounds: Rect, field: *ProtoField) -> used: Rect {
    used: Rect;
    total_used: Rect = get_rect(max_bounds.x, max_bounds.y, 0, 0);
    remaining := max_bounds;
    status: TextStatus = .NORMAL;

    if #complete atom.wire_type == {
        case .VARINT;
            used = draw_hex(atom.value_view, remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx !should_zigzag(field.type) then .GOOD else .VERBOSE;
            used = draw_text(tprint("%", atom.varint), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx should_zigzag(field.type) then .GOOD else .VERBOSE;
            used = draw_text(tprint("% (zig-zag)", atom.varint_zigzag), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);
        case .I64;
            used = draw_hex(atom.value_view, remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx (field.type != .DOUBLE) then .GOOD else .VERBOSE;
            used = draw_text(tprint("int64: %", atom.I64_int), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx (field.type == .DOUBLE) then .GOOD else .VERBOSE;
            used = draw_text(tprint("double: %", atom.I64_float), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);
        case .I32;
            used = draw_hex(atom.value_view, remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx (field.type != .FLOAT) then .GOOD else .VERBOSE;
            used = draw_text(tprint("int32: %", atom.I32_int), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            if field status = ifx (field.type == .FLOAT) then .GOOD else .VERBOSE;
            used = draw_text(tprint("float: %", atom.I32_float), remaining, status);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);
        case .SGROUP; // nothing
        case .EGROUP; // nothing
        case .LEN;
            used = draw_hex(atom.value_view, remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            used = draw_text(tprint("% bytes", atom.length), remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            used = draw_hex(atom.submessage, remaining);
            total_used = bound(total_used, used);
            _, remaining = cut_top(remaining, used.h);

            display_string := field == null || field.type == .STRING;
            if display_string {
                status = ifx field then .GOOD else .NORMAL;
                used = draw_text(tprint("\"%\"", atom.submessage.(string)), remaining, status);
                total_used = bound(total_used, used);
                _, remaining = cut_top(remaining, used.h);
            }
    }

    return total_used;
}

draw_fail :: (atom: ProtobufAtom, max_bounds: Rect) -> used: Rect {
    return draw_hex(atom.failed_view, max_bounds);
}


decompose :: (bytes: []u8, max_bounds: Rect, proto_file: *ProtoFile, resolve_stack: *[..]*ProtoDefinition, definition: *ProtoDefinition = null) -> Rect {
    buf := bytes;
    bounds := max_bounds;

    atom: ProtobufAtom;
    tip: string;
    for :protobuf_atoms atom, range : bytes {
        field: *ProtoField;

        if atom.tag_ok {
            if definition {
                field = lookup_field(definition, atom.field_number);
            }
            used := draw_tag(atom, bounds, field);
            debug_rect(used);

            if atom.value_ok {
                _, bounds_value := cut_left(bounds, used.w + 10*ui_scale);
                used_value := draw_value(atom, bounds_value, field);
                used = bound(used, used_value);
                debug_rect(used);

                right, left := cut_right(used, used_value.w);
                boundary := get_rect(right.x-5*ui_scale, right.y, 1, right.h);
                Simp.immediate_quad(boundary.x, boundary.y, boundary.x+boundary.w, boundary.y+boundary.h, Vector4.{});

                descend_into_message := atom.wire_type == .LEN;
                descend_into_message &&= field == null || field.type == .MESSAGE;
                if descend_into_message {
                    _, bounds = cut_top(bounds, used.h);

                    ok := field && resolve_definition(proto_file, resolve_stack, field.type_name);
                    child_definition := ifx ok then peek(resolve_stack.*);
                    child_bounds := bounds;
                    child_bounds.x += 20;
                    child_bounds.w -= 20;
                    child_bounds = decompose(atom.submessage, child_bounds, proto_file, resolve_stack, child_definition);
                    used = get_rect(bounds.x, bounds.y, child_bounds.w, child_bounds.y - bounds.y);
                    debug_rect(used);
                }
            }

            _, bounds = cut_top(bounds, used.h);
        }

        if atom.failed_view {
            used := draw_fail(atom, bounds);
            _, bounds = cut_top(bounds, used.h);
        }

        _, bounds = cut_top(bounds, pady()*3);

        // Don't keep rendering off-screen
        if bounds.h < 0 {
            break;
        }
    }

    return bounds;
}

debug_rect :: (r: Rect) {
    #if DEBUG_LAYOUT {
        red :: Vector4.{1.0, 0, 0, 1.0};
        Simp.immediate_quad(r.x    , r.y    , r.x    +1, r.y+r.h+1, red);
        Simp.immediate_quad(r.x+r.w, r.y    , r.x+r.w+1, r.y+r.h+1, red);
        Simp.immediate_quad(r.x    , r.y    , r.x+r.w+1, r.y    +1, red);
        Simp.immediate_quad(r.x+r.w, r.y+r.h, r.x    +1, r.y+r.h+1, red);
    }
}

get_selected_binary :: () -> *FileData {
    selected_binary_int = min(selected_binary_int, xx list_binary.count);
    if selected_binary_int >= 1 {
        return *list_binary[selected_binary_int - 1];
    }
    return null;
}

get_selected_proto :: () -> *FileProto {
    selected_proto_int = min(selected_proto_int, xx list_proto.count);
    if selected_proto_int >= 1 && selected_proto_int <= list_proto.count {
        return *list_proto[selected_proto_int - 1];
    }
    return null;
}

get_selected_definition :: () -> *ProtoDefinition {
    proto := get_selected_proto();
    if proto && selected_proto_definition_int >= proto.primary.definitions.count  selected_proto_definition_int = 0;
    if proto && selected_proto_definition_int >= 0 && selected_proto_definition_int < proto.primary.definitions.count {
        i := 0;
        for* proto.primary.definitions {
            if it.kind == .MESSAGE {
                if i == selected_proto_definition_int {
                    return it;
                }
                i += 1;
            }
        }
    }
    return null;
}

lookup_field :: (definition: *ProtoDefinition, field_number: int) -> *ProtoField {
    for* definition.fields {
        if it.field_number == field_number {
            return it;
        }
    }
    return null;
}

register_tooltip :: (text: string, object_position: Rect) {
    tooltip(text, int_data=saved_tooltips.count);
    get_status_flags(object_position);
    array_add(*saved_tooltips, object_position);
}

next_colour :: () -> Vector4 {
    hue := colour_index * 360.0 / 16.5;
    colour_index += 1;
    sat := 1.0;
    value := 1.0;
    r, g, b := hsv_to_rgb(hue, sat, value);
    result: Vector4 = .{r, g, b, 0.4};
    return result;
}

init_fonts :: () {
    pixel_height := cast(int, ui_scale * 18);

    font_bytes :: #run () -> []u8 {
        contents := read_entire_file("resources/OpenSans-BoldItalic.ttf");
        assert(contents != "", "Failed to read font file");
        return contents.([]u8);
    }();

    my_font = Simp.get_font_at_size(font_bytes, pixel_height);
    // smol_font = Simp.get_font_at_size(font_bytes, xx (pixel_height*.85));
    smol_font = Simp.get_font_at_size(font_bytes, xx (pixel_height*1.0));
    assert(my_font != null);
}

select_files :: () -> []string {
    #if OS == .LINUX {
        command :: string.["zenity", "--file-selection", "--multiple", "--separator=\n"];
        ret, output := run_command(..command, capture_and_return_output=true,, temp);
        if ret.exit_code != 0 {
            log("File selection failed: %\n", ret, flags=.WARNING);
        }
        output = trim(output);
        if output {
            files := split(output, "\n",, temp);
            return files;
        }
    } else {
        // TODO: Other operating systems
        // Maybe just use tinyfiledialogs or a similar system?
        // https://github.com/native-toolkit/libtinyfiledialogs
    }
    return .[];
}

input_file :: (path: string, file_type: FileType = .AUTO) -> bool {
    in, ok := file_open(path);
    if !ok return false;
    defer file_close(*in);

    length := file_length(in);
    if length >= MAX_FILE_SIZE {
        // TODO: graphical indication...
        log("File is too large, ignoring it: length=%, path=%", length, path);
        return false;
    }

    contents:, ok = read_entire_file(in);
    if !ok return false;

    proto_file := parse_proto_text(contents, path,, logger=silent);
    if file_type == .AUTO {
        if proto_file.definitions {
            file_type = .PROTO;
        } else {
            file_type = .BYTES;
        }
    }
    if file_type == .PROTO {
        log("=== Input file -> proto. %\n", path);

        fp: *FileProto;
        for* list_proto if it.file_path == path { fp = it; break; }
        if !fp then fp = array_add(*list_proto);

        free(fp.file_path);
        // @leak most of the memory of the existing one, if it was found

        fp.file_path = copy_string(path);
        fp.primary = proto_file;
        add_proto_tree_file(*fp.set, proto_file);
        parse_proto_files_set(*fp.set, ..proto_file.imports, search_dirs=search_directories);
    } else {
        log("=== Input file -> bytes. %\n", path);

        fb: *FileData;
        for* list_binary if it.file_path == path { fb = it; break; }
        if !fb then fb = array_add(*list_binary);

        free(fb.file_path);
        array_reset(*fb.bytes);

        fb.file_path = copy_string(path);
        fb.bytes = xx contents;
    }

    return ok;
}

save_project :: (path: string) -> bool {
    project: Project;
    project.theme = current_theme;
    project.ui_scale = ui_scale;
    for list_binary  array_add(*project.file_bytes, it.file_path);
    for list_proto array_add(*project.file_protos, it.file_path);
    array_add(*project.search_directories, ..search_directories);
    project.selected_file_bytes = selected_binary_int;
    project.selected_proto = selected_proto_int;
    definition := get_selected_definition();
    project.selected_message = ifx definition then definition.name;

    // Not in temp, because it might be big... but it probably won't be really.
    bytes := Serialize(project);
    defer array_reset(*bytes);
    log("Saving project to '%'", path);
    return write_entire_file(path, bytes.(string));
}

load_project :: (path: string) -> bool {
    log("Loading project at '%'", path);
    defer log("Loading finished for '%'", path);
    project: Project;
    // Not in temp, because it might be big... but it probably won't be actually.
    bytes, ok := read_entire_file(path);
    defer free(bytes);
    if !ok {
        log("Failed to read project file '%'", path, flags=.WARNING);
        return false;
    }

    ok = Deserialize(*project, bytes.([]u8));
    defer FreeContents(*project);
    if !ok {
        log("Failed to deserialize project file '%'", path, flags=.WARNING);
        return false;
    }

    // Validate
    if project.theme < 0 || project.theme >= THEME_COUNT then project.theme = xx Default_Themes.Default;

    // Good to go!
    current_theme = project.theme;
    next_ui_scale = clamp(project.ui_scale, UI_SCALE_MIN, UI_SCALE_MAX);
    working_ui_scale = next_ui_scale;
    selected_binary_int = project.selected_file_bytes;
    selected_proto_int = project.selected_proto;
    search_directories.count = 0;
    list_binary.count = 0;
    list_proto.count = 0;
    for project.search_directories {
        array_add(*search_directories, copy_string(it)); // @leak
    }
    for project.file_bytes   input_file(it, .BYTES);
    for project.file_protos  input_file(it, .PROTO);
    if project.selected_message {
        proto := get_selected_proto();
        if proto {
            i := 0;
            for proto.primary.definitions {
                if it.kind == .MESSAGE {
                    if it.name == project.selected_message {
                        selected_proto_definition_int = xx i;
                        break;
                    }
                    i += 1;
                }
            }
        }
    }

    return ok;
}

from_hex_char :: (char: u8) -> u8 {
    if char >= "0" && char <= "9" {
        return char - "0";
    } else if char >= "A" && char <= "F" {
        return char - "A" + 10;
    } else if char >= "a" && char <= "f" {
        return char - "a" + 10;
    } else {
        assert(false, "char must be hex");
        return 0;
    }
}

to_hex_char :: (nibble: u8) -> u8 {
    if nibble < 10 {
        return nibble + "0";
    } else if nibble < 16 {
        return nibble - 10 + "A";
    } else {
        assert(false, "Cannot fit into a single hexadecimal character: %", nibble);
        return "0";
    }
}

build_hex :: (sb: *String_Builder, bytes: []u8, separator := "") {
    for byte : bytes {
        n1 := (byte >> 4) & 0x0F;
        n2 := (byte >> 0) & 0x0F;
        append(sb, to_hex_char(n1));
        append(sb, to_hex_char(n2));
        append(sb, separator);
    }
}

to_hex :: (bytes: []u8) -> string {
    sb: String_Builder;
    init_string_builder(*sb,, temp);
    build_hex(*sb, bytes, " ");
    return builder_to_string(*sb,, temp);
}

silent :: (message: string, data: *void, info: Log_Info) {}

my_font: *Simp.Dynamic_Font;
smol_font: *Simp.Dynamic_Font;

Simp  :: #import "Simp";
Input :: #import "Input";
#import "GetRect_LeftHanded";

#import "Window_Creation";

#import "Basic"()(MEMORY_DEBUGGER=DEBUG_MEMORY);
#import "Math";
#import "System";
#import "String";
#import "File";
#import "Process";

#insert #run generate_jai("protobuf-explorer-project.proto");
