"""
    RankEntry

The pane-number entry of an MPI tab. A Select or Zoom shortcut starts it, digits give the number of a pane, and Enter
applies the action to that pane (see `Gui.shortcut_key!`). This module holds the transitions of the entry, which do
not depend on the window.
"""
module RankEntry

import ..KeyMap: KEY_ESCAPE, KEY_BACKSPACE, KEY_RETURN, KEY_ENTER, MODIFIER_KEYS, MOD_CTRL, MOD_ALT, MOD_META

export Entry, key_step

# The most digits that a pane number can have.
const MAX_DIGITS = 9

"""
    Entry(action, digits)

The entry in progress. `action` is the action of the shortcut that started it (`:select` or `:zoom`), and `digits` holds
the digits typed so far, which may be empty.
"""
struct Entry
    action::Symbol
    digits::String
end

"""
    key_step(entry, key, modifiers, action) -> (next, outcome)

The effect of one key press on the entry. `entry` is the entry in progress, or `nothing` when none is. `key` and
`modifiers` are the Qt key code and modifier bits, and `action` is the action whose shortcut the key press is, or
`nothing` (see `Settings.shortcut_action`). Returns the entry after the key, as `next`, and the outcome:

- `:pass`: no entry is in progress and the key is not a shortcut. `next` is `nothing`, and the key goes to the pane.
- `:start`: no entry is in progress and the key is the shortcut of `action`. `next` is an entry with no digits.
- `:cancel`: Escape, or the shortcut of the entry's own action. `next` is `nothing`.
- `:switch`: the shortcut of the other action. `next` is an entry of that action with no digits.
- `:digit`: a digit was appended to the entry.
- `:backspace`: the last digit was removed. Nothing is removed from an empty entry.
- `:apply`: Enter. `next` is the entry, unchanged, and the caller applies it.
- `:too_long`: a digit beyond `MAX_DIGITS`. `next` is the entry, unchanged.
- `:ignored`: a modifier key pressed alone. `next` is the entry, unchanged.
- `:invalid`: any other key. `next` is the entry, unchanged.

While an entry is in progress, every key press has an outcome other than `:pass`, so no key reaches the pane.
"""
function key_step(entry::Union{Nothing, Entry}, key::Integer, modifiers::Integer, action::Union{Nothing, Symbol})
    k = Int(key)
    m = Int(modifiers)
    if entry === nothing
        action === nothing && return (nothing, :pass)
        return (Entry(action, ""), :start)
    end
    (k == KEY_ESCAPE || action === entry.action) && return (nothing, :cancel)
    action === nothing || return (Entry(action, ""), :switch)
    k in MODIFIER_KEYS && return (entry, :ignored)
    k == KEY_BACKSPACE && return (Entry(entry.action, chop(entry.digits)), :backspace)
    (k == KEY_RETURN || k == KEY_ENTER) && return (entry, :apply)
    if 0x30 <= k <= 0x39 && m & (MOD_CTRL | MOD_ALT | MOD_META) == 0
        length(entry.digits) >= MAX_DIGITS && return (entry, :too_long)
        return (Entry(entry.action, entry.digits * Char(k)), :digit)
    end
    return (entry, :invalid)
end

end # module RankEntry
