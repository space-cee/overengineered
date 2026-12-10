-- Export the manifest's editable assets from a Studio place save.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local shared = require("./_shared")

type AssetNode = shared.InstanceProps
type Instance = roblox.Instance

local pending: { [string]: string } = {}
local activePaths: { [string]: boolean } = {}
local managedFolders: { string } = {}

local function queueExport(instance: Instance, path: string, propertiesOnly: boolean?)
	local projectInstance = instance
	if propertiesOnly then
		projectInstance = instance:Clone()
		projectInstance:ClearAllChildren()
	end

	-- A model with a PrimaryPart takes its pivot from that part.
	if projectInstance:IsA("Model") and projectInstance.PrimaryPart then
		projectInstance.WorldPivotData = nil
	end
	for _, child in projectInstance:GetDescendants() do
		if child:IsA("Model") and child.PrimaryPart then
			child.WorldPivotData = nil
		end
	end

	local pathKey = path:lower()
	assert(not activePaths[pathKey], "Multiple assets map to " .. path)
	pending[path] = roblox.serializeModel({ projectInstance }, path:match("%.rbxmx$") ~= nil)
	activePaths[pathKey] = true
	if propertiesOnly then projectInstance:Destroy() end
end

local function queueFolder(container: Instance, path: string)
	local children = container:GetChildren()
	local names = {}
	for index, child in children do
		names[index] = shared.encodeAssetName(child.Name)
	end

	local totals, used = {}, {}
	for _, name in names do
		local key = name:lower()
		totals[key] = (totals[key] or 0) + 1
	end

	for index, child in children do
		local name = names[index]
		local key = name:lower()
		if totals[key] > 1 then
			used[key] = (used[key] or 0) + 1
			queueExport(child, path .. "/" .. name .. "~" .. used[key] .. ".rbxmx")
		elseif child:IsA("Folder") and #child:GetChildren() > 0 and next(child:GetAttributes()) == nil and #child:GetTags() == 0 then
			-- Directories and model files can share a stem. Encode directory dots to avoid collisions.
			local directory = name:gsub("%.", "%%2E")
			queueFolder(child, path .. "/" .. directory)
		else
			queueExport(child, path .. "/" .. name .. ".rbxmx")
		end
	end
end

local function queueNode(parent: Instance, name: string, node: AssetNode)
	local instance = parent:FindFirstChild(name)
	assert(instance, "Missing required instance " .. parent:GetFullName() .. "." .. name)

	if node.kind then
		local folder = node.kind
		table.insert(managedFolders, folder.root)
		queueFolder(instance, folder.root)
		if folder.props then queueExport(instance, folder.props, true) end
		return
	end

	if node.path then queueExport(instance, node.path, node.children ~= nil) end
	for childName, childNode in node.children or {} do
		queueNode(instance, childName, childNode)
	end
end

local function pruneModels(root: string)
	for _, entry in fs.readDir(root) do
		local path = root .. "/" .. entry
		if fs.isDir(path) then
			pruneModels(path)
			if #fs.readDir(path) == 0 then fs.removeDir(path) end
		elseif entry:lower():match("%.rbxmx?$") and not activePaths[path:lower()] then
			fs.removeFile(path)
			print("Removed " .. path)
		end
	end
end

local function main()
	local source = process.args[1] or "place.rbxl"
	local manifest = serde.decode("json", fs.readFile("./lune/structure.json")) :: shared.Manifest
	local dataModel = roblox.deserializePlace(fs.readFile(source))

	-- A missing instance or serialization failure must leave existing source assets intact.
	for name, node in manifest.game do
		queueNode(dataModel, name, node)
	end

	local written = 0
	for path, data in pending do
		if not fs.isFile(path) or fs.readFile(path) ~= data then
			fs.writeDir(path:match("^(.+)/"))
			fs.writeFile(path, data)
			written += 1
		end
	end
	for _, root in managedFolders do
		if not fs.isDir(root) then fs.writeDir(root) end
		pruneModels(root)
	end
	print("Saved " .. written .. " changed model files from " .. source)
end

local success = shared.protectedCall(main, "Asset export failed")
if not success then process.exit(1) end
