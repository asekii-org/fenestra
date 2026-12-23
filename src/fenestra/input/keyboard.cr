module Fenestra
  # :nodoc:
  # The keyboard layout the compositor sends: keymap, modifier state and
  # compose sequences, through xkbcommon.
  class Keyboard
    # Linux key codes and the keys at their places on a US layout.
    private PHYSICAL = {
      57 => Key::Space, 40 => Key::Apostrophe, 51 => Key::Comma, 12 => Key::Minus, 52 => Key::Period,
      53 => Key::Slash, 11 => Key::Digit0, 2 => Key::Digit1, 3 => Key::Digit2, 4 => Key::Digit3, 5 => Key::Digit4,
      6 => Key::Digit5, 7 => Key::Digit6, 8 => Key::Digit7, 9 => Key::Digit8, 10 => Key::Digit9, 39 => Key::Semicolon,
      13 => Key::Equal, 30 => Key::A, 48 => Key::B, 46 => Key::C, 32 => Key::D, 18 => Key::E, 33 => Key::F,
      34 => Key::G, 35 => Key::H, 23 => Key::I, 36 => Key::J, 37 => Key::K, 38 => Key::L, 50 => Key::M,
      49 => Key::N, 24 => Key::O, 25 => Key::P, 16 => Key::Q, 19 => Key::R, 31 => Key::S, 20 => Key::T,
      22 => Key::U, 47 => Key::V, 17 => Key::W, 45 => Key::X, 21 => Key::Y, 44 => Key::Z, 26 => Key::LeftBracket,
      43 => Key::Backslash, 27 => Key::RightBracket, 41 => Key::Grave, 86 => Key::IntlBackslash, 1 => Key::Escape,
      28 => Key::Enter, 15 => Key::Tab, 14 => Key::Backspace, 110 => Key::Insert, 111 => Key::Delete,
      106 => Key::Right, 105 => Key::Left, 108 => Key::Down, 103 => Key::Up, 104 => Key::PageUp,
      109 => Key::PageDown, 102 => Key::Home, 107 => Key::End, 58 => Key::CapsLock, 70 => Key::ScrollLock,
      69 => Key::NumLock, 99 => Key::PrintScreen, 119 => Key::Pause, 59 => Key::F1, 60 => Key::F2, 61 => Key::F3,
      62 => Key::F4, 63 => Key::F5, 64 => Key::F6, 65 => Key::F7, 66 => Key::F8, 67 => Key::F9, 68 => Key::F10,
      87 => Key::F11, 88 => Key::F12, 183 => Key::F13, 184 => Key::F14, 185 => Key::F15, 186 => Key::F16,
      187 => Key::F17, 188 => Key::F18, 189 => Key::F19, 190 => Key::F20, 191 => Key::F21, 192 => Key::F22,
      193 => Key::F23, 194 => Key::F24, 82 => Key::Keypad0, 79 => Key::Keypad1, 80 => Key::Keypad2,
      81 => Key::Keypad3, 75 => Key::Keypad4, 76 => Key::Keypad5, 77 => Key::Keypad6, 71 => Key::Keypad7,
      72 => Key::Keypad8, 73 => Key::Keypad9, 83 => Key::KeypadDecimal, 98 => Key::KeypadDivide,
      55 => Key::KeypadMultiply, 74 => Key::KeypadSubtract, 78 => Key::KeypadAdd, 96 => Key::KeypadEnter,
      117 => Key::KeypadEqual, 42 => Key::LeftShift, 29 => Key::LeftControl, 56 => Key::LeftAlt,
      125 => Key::LeftSuper, 54 => Key::RightShift, 97 => Key::RightControl, 100 => Key::RightAlt,
      126 => Key::RightSuper, 127 => Key::Menu, 139 => Key::Menu, 113 => Key::Mute, 114 => Key::VolumeDown,
      115 => Key::VolumeUp, 164 => Key::MediaPlayPause, 166 => Key::MediaStop, 165 => Key::MediaPrevious,
      163 => Key::MediaNext,
    }

    # Keysyms other than Latin-1 characters.
    private KEYSYMS = {
      0xff1b => Key::Escape, 0xff0d => Key::Enter, 0xff09 => Key::Tab, 0xfe20 => Key::Tab, 0xff08 => Key::Backspace,
      0xff63 => Key::Insert, 0xffff => Key::Delete, 0xff53 => Key::Right, 0xff51 => Key::Left, 0xff54 => Key::Down,
      0xff52 => Key::Up, 0xff55 => Key::PageUp, 0xff56 => Key::PageDown, 0xff50 => Key::Home, 0xff57 => Key::End,
      0xffe5 => Key::CapsLock, 0xff14 => Key::ScrollLock, 0xff7f => Key::NumLock, 0xff61 => Key::PrintScreen,
      0xff13 => Key::Pause, 0xffb0 => Key::Keypad0, 0xffb1 => Key::Keypad1, 0xffb2 => Key::Keypad2,
      0xffb3 => Key::Keypad3, 0xffb4 => Key::Keypad4, 0xffb5 => Key::Keypad5, 0xffb6 => Key::Keypad6,
      0xffb7 => Key::Keypad7, 0xffb8 => Key::Keypad8, 0xffb9 => Key::Keypad9, 0xffae => Key::KeypadDecimal,
      0xffac => Key::KeypadDecimal, 0xffaf => Key::KeypadDivide, 0xffaa => Key::KeypadMultiply,
      0xffad => Key::KeypadSubtract, 0xffab => Key::KeypadAdd, 0xff8d => Key::KeypadEnter,
      0xffbd => Key::KeypadEqual, 0xff95 => Key::Home, 0xff96 => Key::Left, 0xff97 => Key::Up, 0xff98 => Key::Right,
      0xff99 => Key::Down, 0xff9a => Key::PageUp, 0xff9b => Key::PageDown, 0xff9c => Key::End,
      0xff9d => Key::Keypad5, 0xff9e => Key::Insert, 0xff9f => Key::Delete, 0xffe1 => Key::LeftShift,
      0xffe2 => Key::RightShift, 0xffe3 => Key::LeftControl, 0xffe4 => Key::RightControl, 0xffe9 => Key::LeftAlt,
      0xffea => Key::RightAlt, 0xfe03 => Key::RightAlt, 0xffeb => Key::LeftSuper, 0xffec => Key::RightSuper,
      0xff67 => Key::Menu, 0x1008ff12 => Key::Mute, 0x1008ff11 => Key::VolumeDown, 0x1008ff13 => Key::VolumeUp,
      0x1008ff14 => Key::MediaPlayPause, 0x1008ff31 => Key::MediaPlayPause, 0x1008ff15 => Key::MediaStop,
      0x1008ff16 => Key::MediaPrevious, 0x1008ff17 => Key::MediaNext,
    }

    private CHARS = {
      ' ' => Key::Space, '\'' => Key::Apostrophe, ',' => Key::Comma, '-' => Key::Minus, '.' => Key::Period,
      '/' => Key::Slash, ';' => Key::Semicolon, '=' => Key::Equal, '[' => Key::LeftBracket,
      '\\' => Key::Backslash, ']' => Key::RightBracket, '`' => Key::Grave,
    }

    # Returns the key a keysym names, nil when none does.
    def self.keysym_key(sym : UInt32) : Key?
      if 0x20 <= sym <= 0x7e
        c = sym.chr.downcase
        return Key.new(Key::A.value + (c - 'a')) if 'a' <= c <= 'z'
        return Key.new(Key::Digit0.value + (c - '0')) if '0' <= c <= '9'
        return CHARS[c]?
      end
      return Key.new(Key::F1.value + (sym - 0xffbe).to_i) if 0xffbe <= sym <= 0xffd5
      KEYSYMS[sym.to_i]?
    end

    # Returns the key at Linux key code *code* on a US layout.
    def self.physical(code : UInt32) : Key
      PHYSICAL[code.to_i]? || Key::Unknown
    end

    getter mods = Mods::None
    @context : Void*
    @keymap = Pointer(Void).null
    @state = Pointer(Void).null
    @compose = Pointer(Void).null
    @compose_table = Pointer(Void).null
    # Indexes of the Hyper and Meta virtual modifiers, when the keymap
    # maps them apart from Alt and Super.
    @hyper : UInt32?
    @meta : UInt32?

    def initialize
      @context = LibXkb.xkb_context_new(0)
      raise Error.new("Cannot create an xkbcommon context") if @context.null?
      locale = ENV["LC_ALL"]? || ENV["LC_CTYPE"]? || ENV["LANG"]? || "C"
      @compose_table = LibXkb.xkb_compose_table_new_from_locale(@context, locale, 0)
      @compose = LibXkb.xkb_compose_state_new(@compose_table, 0) unless @compose_table.null?
    end

    # Loads the XKB keymap text in *source*; false when it does not parse.
    def keymap=(source : String) : Bool
      keymap = LibXkb.xkb_keymap_new_from_string(@context, source, LibXkb::KEYMAP_FORMAT_TEXT_V1, 0)
      return false if keymap.null?
      free_keymap
      @keymap = keymap
      @state = LibXkb.xkb_state_new(keymap)
      @hyper = distinct_mod("Hyper")
      @meta = distinct_mod("Meta")
      true
    end

    def loaded? : Bool
      !@state.null?
    end

    # Updates the modifier state from a `wl_keyboard.modifiers` event.
    def modifiers(depressed : UInt32, latched : UInt32, locked : UInt32, group : UInt32) : Nil
      return unless loaded?
      LibXkb.xkb_state_update_mask(@state, depressed, latched, locked, 0, 0, group)
      m = Mods::None
      m |= Mods::Shift if active?("Shift")
      m |= Mods::Control if active?("Control")
      m |= Mods::Alt if active?("Mod1")
      m |= Mods::Super if active?("Mod4")
      m |= Mods::Hyper if @hyper.try { |i| LibXkb.xkb_state_mod_index_is_active(@state, i, LibXkb::STATE_MODS_EFFECTIVE) > 0 }
      m |= Mods::Meta if @meta.try { |i| LibXkb.xkb_state_mod_index_is_active(@state, i, LibXkb::STATE_MODS_EFFECTIVE) > 0 }
      m |= Mods::CapsLock if active?("Lock")
      m |= Mods::NumLock if active?("Mod2")
      @mods = m
    end

    # Returns the index of the virtual modifier *name*, unless it is
    # missing or active along with Alt (Mod1) or Super (Mod4), as most
    # keymaps map Meta and Hyper.
    private def distinct_mod(name : String) : UInt32?
      index = LibXkb.xkb_keymap_mod_get_index(@keymap, name)
      return if index == UInt32::MAX
      probe = LibXkb.xkb_state_new(@keymap)
      begin
        aliased = {"Mod1", "Mod4"}.any? do |real|
          bit = LibXkb.xkb_keymap_mod_get_index(@keymap, real)
          next false if bit == UInt32::MAX
          LibXkb.xkb_state_update_mask(probe, 1_u32 << bit, 0, 0, 0, 0, 0)
          LibXkb.xkb_state_mod_index_is_active(probe, index, LibXkb::STATE_MODS_EFFECTIVE) > 0
        end
        aliased ? nil : index
      ensure
        LibXkb.xkb_state_unref(probe)
      end
    end

    private def active?(name : String) : Bool
      LibXkb.xkb_state_mod_name_is_active(@state, name, LibXkb::STATE_MODS_EFFECTIVE) > 0
    end

    # Returns whether the key with Linux key code *code* repeats.
    def repeats?(code : UInt32) : Bool
      loaded? && LibXkb.xkb_keymap_key_repeats(@keymap, code + 8) != 0
    end

    # Builds the event for the key with Linux key code *code*; text runs
    # through compose sequences on presses and repeats.
    def event(code : UInt32, action : KeyAction) : KeyEvent
      physical = Keyboard.physical(code)
      return KeyEvent.new(physical, physical, action, @mods, code) unless loaded?
      xkb = code + 8
      sym = LibXkb.xkb_state_key_get_one_sym(@state, xkb)
      key = base_key(xkb) || physical
      text = action.release? ? nil : typed(xkb, sym)
      KeyEvent.new(key, physical, action, @mods, code, sym, text)
    end

    # The key of the unshifted symbol in the active layout, so shift+1
    # stays `Key::Digit1`; letters of non-Latin layouts fall back to the
    # physical key.
    private def base_key(xkb : UInt32) : Key?
      layout = LibXkb.xkb_state_key_get_layout(@state, xkb)
      syms = Pointer(UInt32).null
      count = LibXkb.xkb_keymap_key_get_syms_by_level(@keymap, xkb, layout, 0, pointerof(syms))
      return if count < 1
      sym = syms[0]
      Keyboard.keysym_key(sym) || Keyboard.keysym_key(LibXkb.xkb_keysym_to_lower(sym))
    end

    private def typed(xkb : UInt32, sym : UInt32) : String?
      buf = uninitialized UInt8[64]
      if (compose = @compose) && !compose.null? &&
         LibXkb.xkb_compose_state_feed(compose, sym) == LibXkb::COMPOSE_FEED_ACCEPTED
        case LibXkb.xkb_compose_state_get_status(compose)
        when LibXkb::COMPOSE_COMPOSING
          return
        when LibXkb::COMPOSE_COMPOSED
          n = LibXkb.xkb_compose_state_get_utf8(compose, buf.to_unsafe, buf.size)
          LibXkb.xkb_compose_state_reset(compose)
          return printable(String.new(buf.to_unsafe, n))
        when LibXkb::COMPOSE_CANCELLED
          LibXkb.xkb_compose_state_reset(compose)
          return
        end
      end
      n = LibXkb.xkb_state_key_get_utf8(@state, xkb, buf.to_unsafe, buf.size)
      return if n <= 0
      printable(String.new(buf.to_unsafe, Math.min(n, buf.size - 1)))
    end

    # Control characters (Enter, Tab, Escape, ctrl+letter) are keys, not text.
    private def printable(text : String) : String?
      return if text.empty? || text.each_char.any? { |c| c.ord < 0x20 || c.ord == 0x7f }
      text
    end

    private def free_keymap : Nil
      LibXkb.xkb_state_unref(@state) unless @state.null?
      LibXkb.xkb_keymap_unref(@keymap) unless @keymap.null?
      @state = Pointer(Void).null
      @keymap = Pointer(Void).null
    end

    def finalize
      free_keymap
      LibXkb.xkb_compose_state_unref(@compose) unless @compose.null?
      LibXkb.xkb_compose_table_unref(@compose_table) unless @compose_table.null?
      LibXkb.xkb_context_unref(@context)
    end
  end
end
