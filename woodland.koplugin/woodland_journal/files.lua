-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Small file helpers for the feeds page and Are.na notes: JSON files written
-- to a temporary name, flushed and renamed, so a crash leaves the old file.
local M = {}

local function json() return require("dkjson") end

function M.read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- Write data to path through a temporary file. True on success.
function M.write(path, data)
    local temp = path .. "." .. os.time() .. ".part"
    local f = io.open(temp, "wb")
    local written = false
    if f then
        written = f:write(data) and f:flush() and true or false
        -- Onto the storage, not just into memory, before it replaces the old file.
        pcall(function() require("ffi/util").fsyncOpenedFile(f) end)
        written = f:close() and written
    end
    -- A full disk can leave a short file: only a complete one replaces the old.
    if written and M.read(temp) == data and os.rename(temp, path) then return true end
    os.remove(temp)
    return false
end

-- The table saved at path, or nil when the file is missing or unreadable.
function M.readJson(path)
    local s = M.read(path)
    if not s then return nil end
    local ok, value = pcall(json().decode, s)
    if ok and type(value) == "table" then return value end
end

function M.writeJson(path, value)
    return M.write(path, json().encode(value))
end

function M.makeDir(path)
    require("util").makePath(path)
end

return M
