-- The Persian layout in Normal mode (ADR 0235): with Persian typing, the
-- keys are the same keys. Each letter of the standard Persian layout
-- (ISIRI 9147, the system's `ir` layout) maps to the Latin letter on the
-- same key, Shift included where the Persian letter is one character
-- (Shift's vowel marks combine with the letter before, and are left out),
-- and the Persian digits are counts.
local M = {}

-- { Persian, Latin } by key, row by row.
M.pairs = {
  -- q w e r t y u i o p [ ]
  { "ض", "q" }, { "ص", "w" }, { "ث", "e" }, { "ق", "r" }, { "ف", "t" }, { "غ", "y" },
  { "ع", "u" }, { "ه", "i" }, { "خ", "o" }, { "ح", "p" }, { "ج", "[" }, { "چ", "]" },
  -- a s d f g h j k l ; '
  { "ش", "a" }, { "س", "s" }, { "ی", "d" }, { "ب", "f" }, { "ل", "g" }, { "ا", "h" },
  { "ت", "j" }, { "ن", "k" }, { "م", "l" }, { "ک", ";" }, { "گ", "'" },
  -- z x c v b n m ,
  { "ظ", "z" }, { "ط", "x" }, { "ز", "c" }, { "ر", "v" }, { "ذ", "b" }, { "د", "n" },
  { "پ", "m" }, { "و", "," },
  -- Shift: A S D F G H J K L, Z C M, ?
  { "ؤ", "A" }, { "ئ", "S" }, { "ي", "D" }, { "إ", "F" }, { "أ", "G" }, { "آ", "H" },
  { "ة", "J" }, { "»", "K" }, { "«", "L" }, { "ك", "Z" }, { "ژ", "C" }, { "ء", "M" },
  { "؟", "?" },
  -- Digits.
  { "۱", "1" }, { "۲", "2" }, { "۳", "3" }, { "۴", "4" }, { "۵", "5" },
  { "۶", "6" }, { "۷", "7" }, { "۸", "8" }, { "۹", "9" }, { "۰", "0" },
}

--- The 'langmap' value: "ضq,صw,..." with langmap's specials escaped.
function M.value()
  local parts = {}
  for _, p in ipairs(M.pairs) do
    local to = p[2]
    if to == "," or to == ";" or to == "\\" or to == '"' then
      to = "\\" .. to
    end
    parts[#parts + 1] = p[1] .. to
  end
  return table.concat(parts, ",")
end

function M.setup()
  vim.o.langmap = M.value()
  -- Mappings are typed through the map too ('langremap' off).
  vim.o.langremap = false
end

return M
