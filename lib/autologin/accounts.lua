-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    autologin.accounts - the account base and its rules, with no game and no
    DLL in them (TEST-2: lib/autologin/test/autologin_test.lua).

    The base is the table autologin has always written: one entry per account,
        {nick, 'ip:port', lastSeen, secondsPlayed, {{id = dialogId, text = password}, ...}}
    Passwords are encrypted on disk as "AES1:<b64 iv>:<b64 ct>" and plain in
    memory. The crypto (crypto_lua, a Windows DLL) is passed in, so the format
    and the flow run under plain luajit with a stand-in.
]]

local M = { _VERSION = '0.1.0' }

local bit = require('bit')

local PREFIX = 'AES1:'

--- Byte-wise XOR against a repeating key (machine-wraps the data key).
function M.xorStream(data, keyBytes)
    local n = #keyBytes
    if n == 0 then return data end
    local out = {}
    for i = 1, #data do
        out[i] = string.char(bit.bxor(data:byte(i), keyBytes:byte((i - 1) % n + 1)))
    end
    return table.concat(out)
end

--- True when a stored password is still ciphertext (a failed decrypt).
function M.isCiphertext(text)
    return type(text) == 'string' and text:sub(1, #PREFIX) == PREFIX
end

--[[
    encField(crypto, key, plain) / decField(crypto, key, stored)

    crypto nil (not ready) passes the text through, so a login never breaks
    on a missing DLL. A stored value that is not AES1 (a plaintext or legacy
    base) is returned as it is, and so is one that fails to decrypt - which
    isCiphertext() then catches before anything is sent.
]]
function M.encField(crypto, key, plain)
    if not crypto or type(plain) ~= 'string' then return plain end
    local ok, out = pcall(function()
        local iv = crypto.aes_generate_iv()
        return PREFIX .. crypto.base64_encode(iv) .. ':' .. crypto.base64_encode(crypto.aes_encode(plain, key, iv))
    end)
    return ok and out or plain
end

function M.decField(crypto, key, stored)
    if type(stored) ~= 'string' then return stored end
    local ivB, ctB = stored:match('^AES1:(.-):(.*)$')
    if not ivB or not crypto then return stored end
    local ok, pt = pcall(function()
        return crypto.aes_decode(crypto.base64_decode(ctB), key, crypto.base64_decode(ivB))
    end)
    return ok and pt or stored
end

--- Apply fn to every password field of a base (in place). -> data
function M.mapPasswords(data, fn)
    if type(data) ~= 'table' then return data end
    for _, acc in pairs(data) do
        if type(acc) == 'table' and type(acc[5]) == 'table' then
            for _, entry in pairs(acc[5]) do
                if type(entry) == 'table' and type(entry.text) == 'string' then
                    entry.text = fn(entry.text)
                end
            end
        end
    end
    return data
end

--- True when any password is still ciphertext after a load: the key and the
--- base do not belong together.
function M.hasEncryptedRemnant(data)
    local found = false
    M.mapPasswords(data, function(text)
        if M.isCiphertext(text) then found = true end
        return text
    end)
    return found
end

--- The account for a nick on an 'ip:port', or -1.
function M.findAcc(data, nick, address)
    for k, v in pairs(data or {}) do
        if nick == v[1] and address == v[2] then return k end
    end
    return -1
end

--- The saved answer for a dialog id within an account, or -1.
function M.findDialog(acc, dialogId)
    for k, v in pairs(acc and acc[5] or {}) do
        if v.id == dialogId then return k end
    end
    return -1
end

--[[
    Is this a dialog autologin answers? An input (style 1) or password
    (style 3) box - and never dialog 5, the change-password dialog, whatever
    its style. (The old test, `style == 1 or style == 3 and id ~= 5`, read as
    `style == 1 or (style == 3 and id ~= 5)`: a style-1 dialog 5 was answered
    with the login password.)
]]
M.CHANGE_PASSWORD_DIALOG = 5
function M.isLoginDialog(style, dialogId)
    return (style == 1 or style == 3) and dialogId ~= M.CHANGE_PASSWORD_DIALOG
end

--- Mask a password for display when hidePass is on.
function M.hidePass(password, hide)
    if not hide then return password end
    return (tostring(password):gsub('.', '*'))
end

return M
