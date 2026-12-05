module Fenestra
  # :nodoc:
  @[Link("xkbcommon")]
  lib LibXkb
    KEYMAP_FORMAT_TEXT_V1 = 1
    STATE_MODS_EFFECTIVE  = 1 << 3

    COMPOSE_FEED_ACCEPTED = 1
    COMPOSE_NOTHING       = 0
    COMPOSE_COMPOSING     = 1
    COMPOSE_COMPOSED      = 2
    COMPOSE_CANCELLED     = 3

    fun xkb_context_new(flags : Int32) : Void*
    fun xkb_context_unref(context : Void*) : Void
    fun xkb_keymap_new_from_string(context : Void*, string : UInt8*, format : Int32, flags : Int32) : Void*
    fun xkb_keymap_unref(keymap : Void*) : Void
    fun xkb_keymap_mod_get_index(keymap : Void*, name : UInt8*) : UInt32
    fun xkb_keymap_key_repeats(keymap : Void*, key : UInt32) : Int32
    fun xkb_keymap_key_get_syms_by_level(keymap : Void*, key : UInt32, layout : UInt32, level : UInt32,
                                         syms : UInt32**) : Int32
    fun xkb_state_new(keymap : Void*) : Void*
    fun xkb_state_unref(state : Void*) : Void
    fun xkb_state_update_mask(state : Void*, depressed : UInt32, latched : UInt32, locked : UInt32,
                              depressed_layout : UInt32, latched_layout : UInt32, locked_layout : UInt32) : Int32
    fun xkb_state_key_get_one_sym(state : Void*, key : UInt32) : UInt32
    fun xkb_state_key_get_layout(state : Void*, key : UInt32) : UInt32
    fun xkb_state_key_get_utf8(state : Void*, key : UInt32, buffer : UInt8*, size : LibC::SizeT) : Int32
    fun xkb_state_mod_index_is_active(state : Void*, index : UInt32, type : Int32) : Int32
    fun xkb_state_mod_name_is_active(state : Void*, name : UInt8*, type : Int32) : Int32
    fun xkb_keysym_to_utf8(keysym : UInt32, buffer : UInt8*, size : LibC::SizeT) : Int32
    fun xkb_keysym_to_lower(keysym : UInt32) : UInt32

    fun xkb_compose_table_new_from_locale(context : Void*, locale : UInt8*, flags : Int32) : Void*
    fun xkb_compose_table_unref(table : Void*) : Void
    fun xkb_compose_state_new(table : Void*, flags : Int32) : Void*
    fun xkb_compose_state_unref(state : Void*) : Void
    fun xkb_compose_state_feed(state : Void*, keysym : UInt32) : Int32
    fun xkb_compose_state_reset(state : Void*) : Void
    fun xkb_compose_state_get_status(state : Void*) : Int32
    fun xkb_compose_state_get_utf8(state : Void*, buffer : UInt8*, size : LibC::SizeT) : Int32
  end
end
