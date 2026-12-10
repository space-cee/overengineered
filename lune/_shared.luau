export type InstanceProps = {
	kind: nil | {
		kind: "folder",
		realtype: string | nil,
		props: string | nil,
		root: string,
	},
	path: string | nil,
	children: { [string]: InstanceProps },
}
export type Manifest = {
	game: { [string]: any },
}

local module = { }

module.colors = {
	BLUE = "\27[34m",
	YELLOW = "\27[33m",
	RED = "\27[31m",
	LIME = "\27[32m",
	RESET = "\27[0m",
}

module.criticalErrors = {}

local function escapeByte(character: string): string
	return string.format("%%%02X", string.byte(character))
end

-- Folder exports retain instance names while using legal Windows path segments.
function module.encodeAssetName(name: string): string
	if name == "" then return "%00" end
	local encoded = name:gsub('[%%~<>:"/\\|?*%c]', escapeByte)
	encoded = encoded:gsub("[. ]+$", function(tail)
		return (tail:gsub(".", escapeByte))
	end)
	local stem = (encoded:match("^[^.]+") or ""):upper()
	if stem == "CON" or stem == "PRN" or stem == "AUX" or stem == "NUL" or stem:match("^COM[1-9]$") or stem:match("^LPT[1-9]$") then
		encoded = escapeByte(encoded:sub(1, 1)) .. encoded:sub(2)
	end
	return encoded
end

function module.decodeAssetName(name: string): string
	if name == "%00" then return "" end
	return (name:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

function module.log(message: string)
	print(message .. module.colors.RESET)
end
function module.warn(message: unknown, depth: number?)
	module.log(`{module.colors.YELLOW}[WARN] {string.rep("  ", depth or 0)}{message}`)
end
function module.logError(message: string, errorDetail: string?)
	local fullMessage = message .. (errorDetail and ": " .. tostring(errorDetail) or "")
	module.log(fullMessage)
	table.insert(module.criticalErrors, fullMessage)
end

function module.protectedCall<T>(func: (...any) -> T, errorMessage: string, ...): (boolean, T)
	local success, result = pcall(func, ...)
	if not success then
		module.logError(errorMessage .. ": " .. tostring(result))
	end
	return success, result
end

return module
