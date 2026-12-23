module Fenestra
  # A key on the keyboard, named after its place on a US layout for
  # `KeyEvent#physical` and after what the layout makes of it for
  # `KeyEvent#key`.
  enum Key
    Unknown
    Space
    Apostrophe
    Comma
    Minus
    Period
    Slash
    Digit0
    Digit1
    Digit2
    Digit3
    Digit4
    Digit5
    Digit6
    Digit7
    Digit8
    Digit9
    Semicolon
    Equal
    A
    B
    C
    D
    E
    F
    G
    H
    I
    J
    K
    L
    M
    N
    O
    P
    Q
    R
    S
    T
    U
    V
    W
    X
    Y
    Z
    LeftBracket
    Backslash
    RightBracket
    Grave
    # The extra key next to left shift on ISO keyboards.
    IntlBackslash
    Escape
    Enter
    Tab
    Backspace
    Insert
    Delete
    Right
    Left
    Down
    Up
    PageUp
    PageDown
    Home
    End
    CapsLock
    ScrollLock
    NumLock
    PrintScreen
    Pause
    F1
    F2
    F3
    F4
    F5
    F6
    F7
    F8
    F9
    F10
    F11
    F12
    F13
    F14
    F15
    F16
    F17
    F18
    F19
    F20
    F21
    F22
    F23
    F24
    Keypad0
    Keypad1
    Keypad2
    Keypad3
    Keypad4
    Keypad5
    Keypad6
    Keypad7
    Keypad8
    Keypad9
    KeypadDecimal
    KeypadDivide
    KeypadMultiply
    KeypadSubtract
    KeypadAdd
    KeypadEnter
    KeypadEqual
    LeftShift
    LeftControl
    LeftAlt
    LeftSuper
    RightShift
    RightControl
    RightAlt
    RightSuper
    Menu
    Mute
    VolumeDown
    VolumeUp
    MediaPlayPause
    MediaStop
    MediaPrevious
    MediaNext
  end

  # Modifier keys held, and lock keys on, with the bits of kitty's
  # keyboard and mouse protocols.
  @[Flags]
  enum Mods
    Shift
    Alt
    Control
    Super
    Hyper
    Meta
    CapsLock
    NumLock

    # Returns the modifiers without the lock keys.
    def held : Mods
      self & ~(CapsLock | NumLock)
    end
  end

  # What a key did.
  enum KeyAction
    Press
    Repeat
    Release
  end

  # A key with modifiers, for matching key events against shortcuts.
  record Combo, key : Key, mods : Mods = Mods::None do
    # Returns the combination *text* names, such as `"ctrl+shift+f12"`:
    # modifiers `shift`, `ctrl`/`control`, `alt`, `super`, `hyper`, `meta`, then a
    # `Key` name in any case, or the character of a letter, digit or
    # punctuation key.
    #
    # Raises `ArgumentError` for unknown names.
    # ameba:disable Metrics/CyclomaticComplexity
    def self.parse(text : String) : Combo
      parts = text.split('+').map(&.strip)
      raise ArgumentError.new("Empty key combination") if parts.empty? || parts.last.empty?
      mods = Mods::None
      parts[0...-1].each do |name|
        mods |= case name.downcase
                when "shift"           then Mods::Shift
                when "ctrl", "control" then Mods::Control
                when "alt"             then Mods::Alt
                when "super"           then Mods::Super
                when "hyper"           then Mods::Hyper
                when "meta"            then Mods::Meta
                else                        raise ArgumentError.new("Unknown modifier #{name.inspect} in #{text.inspect}")
                end
      end
      name = parts.last
      key = Key.parse?(name) || (name.size == 1 ? Combo.char_key(name[0]) : nil)
      raise ArgumentError.new("Unknown key #{name.inspect} in #{text.inspect}") if key.nil? || key.unknown?
      new(key, mods)
    end

    # Returns true when *event* presses or repeats this combination's key
    # with exactly its modifiers, lock keys aside.
    def matches?(event : KeyEvent) : Bool
      !event.action.release? && event.key == key && event.mods.held == mods
    end

    def to_s(io : IO) : Nil
      io << "shift+" if mods.shift?
      io << "ctrl+" if mods.control?
      io << "alt+" if mods.alt?
      io << "super+" if mods.super?
      io << "hyper+" if mods.hyper?
      io << "meta+" if mods.meta?
      io << key.to_s.downcase
    end

    protected def self.char_key(char : Char) : Key?
      Keyboard.keysym_key(char.downcase.ord.to_u32)
    end
  end
end
