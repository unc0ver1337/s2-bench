-- Config Builder 2.0
-- Set catalogUrl to the Raw URL of your uploaded TSV catalog.

local catalogUrl = "https://pastebin.com/raw/PASTE_ID"
local configPath = gg.EXT_STORAGE .. "/builder.cfg"
local configKey = 59
local configTitle = "Config Builder 2.0"

local function transformConfig(text, direction)
    local bytes = {}
    local length = #text
    local state = 0

    for index = 1, length do
        state = state + length * configKey
        local mixed = ((state >> (length % 32)) << 2) | (state >> 4)
        local shift = ((mixed % 255) * (state & index)) % 64
        bytes[index] = string.char((text:byte(index) + direction * shift) % 256)
    end

    return table.concat(bytes)
end

local function readConfigs()
    local file = io.open(configPath, "rb")
    if not file then
        return {}
    end
    local encoded, reason = file:read("*a")
    file:close()
    if not encoded then
        return nil, reason
    end
    local chunk, errorMessage = load(transformConfig(encoded, -1), "@builder.cfg", "t", {})
    if not chunk then
        return nil, errorMessage
    end
    local ok, configs = pcall(chunk)
    if not ok or type(configs) ~= "table" then
        return nil, "Invalid builder.cfg"
    end
    local function validItem(item)
        return type(item) == "table" and type(item.name) == "string"
            and type(item.id) == "number" and item.id % 1 == 0 and item.id > 0
    end
    for _, config in ipairs(configs) do
        if type(config) ~= "table" or type(config.name) ~= "string" or type(config.changes) ~= "table" then
            return nil, "Invalid config entry"
        end
        for _, change in ipairs(config.changes) do
            if type(change) ~= "table" or not validItem(change.search) or not validItem(change.edit) then
                return nil, "Invalid config change"
            end
        end
    end
    return configs
end

local function saveConfigs(configs)
    local function itemLiteral(item)
        return string.format("{id=%d,name=%q}", item.id, item.name)
    end
    local parts = {"return {"}
    for _, config in ipairs(configs) do
        parts[#parts + 1] = string.format("{name=%q,changes={", config.name)
        for _, change in ipairs(config.changes) do
            parts[#parts + 1] = "{search=" .. itemLiteral(change.search)
                .. ",edit=" .. itemLiteral(change.edit) .. "},"
        end
        parts[#parts + 1] = "}},"
    end
    parts[#parts + 1] = "}"

    local temporary = configPath .. ".tmp"
    local file, reason = io.open(temporary, "wb")
    if not file then
        return nil, reason
    end
    local written, writeError = file:write(transformConfig(table.concat(parts), 1))
    local closed, closeError = file:close()
    if not written or not closed then
        os.remove(temporary)
        return nil, writeError or closeError
    end
    local renamed, renameError = os.rename(temporary, configPath)
    if not renamed then
        os.remove(temporary)
        return nil, renameError
    end
    gg.toast("Configs saved")
    return true
end

local function searchKey(text)
    return text:lower():gsub("[%s%p]+", "")
end

local function parseCatalog(body)
    local items, seen = {}, {}
    local row = 0
    for line in (body:gsub("^\239\187\191", "") .. "\n"):gmatch("([^\n]*)\n") do
        line = line:gsub("\r$", "")
        row = row + 1
        if row == 1 then
            if line ~= "CFG_BUILDER_ITEMS_V2" then
                return nil, "Wrong catalog format. Use the Raw URL of cfg-builder-items.tsv."
            end
        elseif line ~= "" then
            local id, symbol, name = line:match("^(%d+)\t([%w_]+)\t([^\t]+)$")
            id = tonumber(id)
            if not id or id < 1 or id > 2147483647 or seen[id] then
                return nil, "Invalid catalog row " .. row
            end
            seen[id] = true
            items[#items + 1] = {
                id = id, name = name, symbol = symbol,
                nameKey = searchKey(name), symbolKey = searchKey(symbol),
            }
        end
    end
    if #items == 0 then
        return nil, "Catalog is empty"
    end
    return items
end

local function loadCatalog()
    if catalogUrl == "https://pastebin.com/raw/PASTE_ID" then
        return nil, "Set catalogUrl to the Raw URL of your Pastebin catalog."
    end
    local ok, response = pcall(gg.makeRequest, catalogUrl)
    if not ok or type(response) ~= "table" or type(response.content) ~= "string" then
        return nil, "Catalog download failed"
    end
    if response.code and tonumber(response.code) ~= 200 then
        return nil, "Catalog HTTP status: " .. tostring(response.code)
    end
    return parseCatalog(response.content)
end

local function quoted(text)
    return "«" .. text .. "»"
end

local function findItems(items, input)
    local trimmed = input:match("^%s*(.-)%s*$")
    local exactId = trimmed:match("^#?(%d+)$")
    if exactId then
        local id = tonumber(exactId)
        for _, item in ipairs(items) do
            if item.id == id then return {item} end
        end
        return {}
    end

    local query = searchKey(trimmed)
    if query == "" then
        return {}
    end
    local words = {}
    for token in trimmed:gmatch("%S+") do
        local key = searchKey(token)
        if key ~= "" then words[#words + 1] = key end
    end

    -- Buckets keep the catalog's ID order within each relevance tier.
    local ranked = {{}, {}, {}, {}}
    for _, item in ipairs(items) do
        local name, symbol = item.nameKey, item.symbolKey
        local rank
        if name == query or symbol == query then
            rank = 1
        elseif name:sub(1, #query) == query or symbol:sub(1, #query) == query then
            rank = 2
        elseif name:find(query, 1, true) or symbol:find(query, 1, true) then
            rank = 3
        elseif #words > 1 then
            local all = true
            for _, word in ipairs(words) do
                if not name:find(word, 1, true) and not symbol:find(word, 1, true) then
                    all = false
                    break
                end
            end
            if all then rank = 4 end
        end
        if rank then ranked[rank][#ranked[rank] + 1] = item end
    end
    local results = {}
    for _, bucket in ipairs(ranked) do
        for _, item in ipairs(bucket) do results[#results + 1] = item end
    end
    return results
end

local function chooseItem(items, action, initialName, sourceName)
    local input = gg.prompt({"Item to " .. action .. " (name, words or ID)"}, {initialName}, {"text"})
    if not input then
        return
    end
    local results = findItems(items, input[1] or "")
    if #results == 0 then
        gg.toast("No items found")
        return
    end

    local page, pageSize = 1, 50
    local pages = math.ceil(#results / pageSize)
    while true do
        local first = (page - 1) * pageSize + 1
        local last = math.min(first + pageSize - 1, #results)
        local labels = {}
        for index = first, last do
            local item = results[index]
            labels[#labels + 1] = item.name .. "  [#" .. item.id .. "]"
        end
        local previous, following
        if page > 1 then
            previous = #labels + 1
            labels[previous] = "[Previous page]"
        end
        if page < pages then
            following = #labels + 1
            labels[following] = "[Next page]"
        end
        labels[#labels + 1] = "[Back]"
        local title = string.format("Items found: %d | Page %d/%d", #results, page, pages)
        if sourceName then title = sourceName .. "\n" .. title end
        local selected = gg.choice(labels, nil, title)
        if not selected or selected == #labels then return end
        if selected == previous then
            page = page - 1
        elseif selected == following then
            page = page + 1
        else
            return results[first + selected - 1]
        end
    end
end

local function itemReference(item)
    return {id = item.id, name = item.name}
end

local function addChange(config, items)
    local source = chooseItem(items, "find")
    if not source then
        return
    end
    local replacement = chooseItem(items, "replace", nil, source.name)
    if replacement then
        config.changes[#config.changes + 1] = {
            search = itemReference(source),
            edit = itemReference(replacement),
        }
    end
end

local function changeName(change)
    return change.search.name .. " - " .. change.edit.name
end

local function editChange(config, index, items)
    local change = config.changes[index]
    local action = gg.choice(
        {"[rewrite the change]", "[remove the change]", "[back]"},
        nil,
        "Choose a function for the change " .. quoted(changeName(change))
    )

    if action == 1 then
        local replacement = chooseItem(items, "replace", change.edit.name, change.search.name)
        if replacement then
            change.edit = itemReference(replacement)
        end
    elseif action == 2 then
        table.remove(config.changes, index)
    else
        return true
    end
end

local function manageChanges(config, items)
    while true do
        local count = #config.changes
        local labels = {}
        for index, change in ipairs(config.changes) do
            labels[index] = quoted(changeName(change))
        end
        labels[count + 1] = "[add change]"
        labels[count + 2] = "[back]"

        local selected = gg.choice(labels, nil, "Total changes: " .. count .. "\nChoose the change:")
        if selected == count + 1 then
            addChange(config, items)
            return false
        elseif selected and selected <= count then
            if not editChange(config, selected, items) then
                return false
            end
        else
            return true
        end
    end
end

local function applyConfig(config, propertyOffset)
    if #config.changes == 0 then
        return 0
    end
    local edits, byAddress = {}, {}
    gg.clearResults()
    gg.setRanges(gg.REGION_ANONYMOUS)

    -- Search each source ID once. If an ID is repeated, the last replacement wins.
    local replacements, sourceIds = {}, {}
    for _, change in ipairs(config.changes) do
        local id = change.search.id
        if replacements[id] == nil then sourceIds[#sourceIds + 1] = id end
        replacements[id] = change.edit.id
    end

    for _, id in ipairs(sourceIds) do
        local status = gg.searchNumber(id, gg.TYPE_DWORD or 4)
        if type(status) == "string" then error(status, 0) end
        local count = gg.getResultsCount()
        if count > 0 then
            local results = gg.getResults(count)
            if type(results) ~= "table" then error(tostring(results), 0) end
            local fields, properties = {}, {}
            for index, result in ipairs(results) do
                fields[index] = {address = result.address + 16, flags = gg.TYPE_DWORD or 4}
                properties[index] = {address = result.address + propertyOffset, flags = gg.TYPE_QWORD}
            end
            fields = gg.getValues(fields)
            properties = gg.getValues(properties)
            if type(fields) ~= "table" or type(properties) ~= "table" then
                error("Cannot read item fields", 0)
            end
            for index, field in ipairs(fields) do
                local value = tonumber(field.value)
                local property = properties[index] and tonumber(properties[index].value)
                if (value and value >= 380 and value <= 399) or property == 1099511627776 then
                    local address = results[index].address
                    local edit = byAddress[address]
                    if edit then
                        edit.value = replacements[id]
                    else
                        edit = {address = address, flags = results[index].flags, value = replacements[id]}
                        edits[#edits + 1], byAddress[address] = edit, edit
                    end
                end
            end
        end
        gg.clearResults()
    end

    if #edits > 0 then
        local status = gg.setValues(edits)
        if status ~= true then error(tostring(status), 0) end
    end
    return #edits
end

local function promptConfigName(initialName)
    local defaults = initialName and {initialName} or {}
    local result = gg.prompt({"Enter name of config:", "[back]"}, defaults, {"text", "checkBox"})
    if result then
        local name = result[1]
        return name ~= "" and name or nil, result[2]
    end
end

local function manageConfig(configs, index, items, propertyOffset)
    local config = configs[index]
    while true do
        local action = gg.choice(
            {"[changes]", "[load the config]", "[rename the config]", "[remove the config]", "[back]"},
            nil,
            "Choose a function for the config " .. quoted(config.name)
        )
        if action == 1 then
            if not manageChanges(config, items) then
                return
            end
        elseif action == 2 then
            local ok, result = pcall(applyConfig, config, propertyOffset)
            if ok then
                gg.toast(string.format("Updated: %d", result))
            else
                gg.clearResults()
                gg.alert(tostring(result))
            end
            return
        elseif action == 3 then
            local name, reopenMenu = promptConfigName(config.name)
            config.name = name or config.name
            if not reopenMenu then
                return
            end
        elseif action == 4 then
            table.remove(configs, index)
            return
        else
            return true
        end
    end
end

local function showConfigMenu(configs, items, propertyOffset)
    local count = #configs
    local labels = {}
    for index, config in ipairs(configs) do
        labels[index] = quoted(config.name)
    end
    labels[count + 1] = "[add config]"
    labels[count + 2] = "[save]"
    labels[count + 3] = "[exit]"

    local selected = gg.choice(labels, nil, configTitle .. "\nTotal configs: " .. count .. "\nChoose the config:")
    if selected == count + 3 then
        gg.setVisible(true)
        return false
    elseif selected == count + 2 then
        local saved, reason = saveConfigs(configs)
        if not saved then gg.alert("Save failed: " .. tostring(reason)) end
        return
    elseif selected == count + 1 then
        local name, reopenMenu = promptConfigName()
        if name then
            configs[count + 1] = {name = name, changes = {}}
        end
        return reopenMenu and true or nil
    elseif selected then
        return manageConfig(configs, selected, items, propertyOffset)
    end
end

local function SkinChanger()
    local items, catalogError = loadCatalog()
    if not items then
        gg.alert(catalogError)
        return
    end
    local configs, configError = readConfigs()
    if not configs then
        gg.alert("Cannot read builder.cfg: " .. tostring(configError))
        return
    end
    local target = gg.getTargetInfo()
    if type(target) ~= "table" then
        gg.alert("Select a target process first")
        return
    end
    local propertyOffset = target.x64 and 12 or 8
    gg.setVisible(true)

    while true do
        if gg.isVisible() then
            gg.setVisible(false)
            while true do
                local nextAction = showConfigMenu(configs, items, propertyOffset)
                if nextAction == false then
                    return
                elseif nextAction == nil then
                    break
                end
            end
        else
            gg.sleep(100)
        end
    end
end

return SkinChanger()

