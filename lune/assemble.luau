--[[
  Place Builder Script
  Reads a `structure.json` manifest to build a Roblox place file (`.rbxl`).
  This script recursively processes a structure of folders and model files (.rbxm/.rbxmx)
  and assembles them into a new DataModel.
]]

-- Required modules
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local process = require("@lune/process")
local serde = require("@lune/serde")
local shared = require("./_shared")

--------------------------------------------------------------------------------
-- Configuration
--------------------------------------------------------------------------------
local omitSigning = table.find(process.args, "--no-studio-key") ~= nil
local project = if process.args[1] == "--no-studio-key" then nil else process.args[1]
local CONFIG = {
	ManifestPath = "./lune/structure.json",
	OutputPath = "place.rbxl",
	RojoConfigPath = if project == "--assets-only" then nil else (project or "default.project.json"),
}

-- Table for special containers
local SPECIAL_CONTAINERS = {
	StarterPlayerScripts = "StarterPlayerScripts",
	StarterCharacterScripts = "StarterCharacterScripts",
}

--------------------------------------------------------------------------------
-- Utility Functions
--------------------------------------------------------------------------------
local missingFiles = {}
local criticalErrors = shared.criticalErrors

local BLUE = shared.colors.BLUE
local LIME = shared.colors.LIME
local RESET = shared.colors.RESET

--------------------------------------------------------------------------------
-- Core Functions
--------------------------------------------------------------------------------
local function loadAndPlaceModel(filePath: string, parent: roblox.Instance, name: string?): { roblox.Instance }
	if not fs.isFile(filePath) then
		table.insert(missingFiles, filePath)
		return {}
	end

	local success, contents = shared.protectedCall(function() return fs.readFile(filePath) end, "Failed to read file: " .. filePath)
	if not success then return {} end

	local success2, localInstances = shared.protectedCall(function() return roblox.deserializeModel(contents) end, "Failed to deserialize: " .. filePath)
	if not success2 then return {} end

	if #localInstances == 0 then
		return {}
	end

	for _, inst in ipairs(localInstances) do
		if name then inst.Name = name end
		print("Placing instance " .. BLUE .. inst.Name .. RESET)
		print("  from " .. LIME .. filePath .. RESET)
		print("  into " .. LIME .. (if parent:IsA('DataModel') then "game" else parent:GetFullName()) .. RESET .. "..")
		local success3 = shared.protectedCall(function() inst.Parent = parent end, "Failed to parent instance '" .. inst.Name .. "' from " .. filePath .. " to " .. parent:GetFullName())
		if not success3 then
			return {}
		end
	end

	return localInstances
end

local function createOrFindInstance(name: string, parent: roblox.Instance, className: string?): roblox.Instance
	local instance = parent:FindFirstChild(name)
	if not instance then
		local actualClassName = SPECIAL_CONTAINERS[name] or className or "Folder"
		print("Creating instance: " .. BLUE .. name .. RESET .. " of class " .. BLUE .. actualClassName .. RESET .. " in " .. LIME .. parent:GetFullName() .. RESET)
		instance = roblox.Instance.new(actualClassName)
		instance.Name = name
		instance.Parent = parent
	else
		print("Found existing container: " .. LIME .. instance:GetFullName() .. RESET .. " of class " .. BLUE .. instance.ClassName .. RESET)
	end
	return instance
end

local function processFolder(rootPath: string, parent: roblox.Instance): boolean
	if not fs.isDir(rootPath) then
		table.insert(missingFiles, rootPath)
		return false
	end

	local files = fs.readDir(rootPath)
	table.sort(files)
	local complete = true
	for _, fileName in files do
		local filePath = rootPath .. "/" .. fileName
		if fs.isDir(filePath) then
			local folder = createOrFindInstance(shared.decodeAssetName(fileName), parent)
			if not processFolder(filePath, folder) then complete = false end
		else
			local stem = fileName:match("^(.+)%.rbxmx?$")
			if stem then
				-- Numbered exports carry their original instance name.
				local name = if stem:match("~%d+$") then nil else shared.decodeAssetName(stem)
				if #loadAndPlaceModel(filePath, parent, name) == 0 then complete = false end
			end
		end
	end
	return complete
end

local function processNode(props: shared.InstanceProps, name: string, parent: roblox.Instance): boolean
	if props.kind and props.kind.kind == "folder" then
		local instance: roblox.Instance
		if props.kind.props then
			instance = loadAndPlaceModel(props.kind.props, parent, name)[1]
			if not instance then return false end
		else
			instance = createOrFindInstance(name, parent, props.kind.realtype)
		end

		return processFolder(props.kind.root, instance)
	end

	local instance: roblox.Instance
	if props.path then
		local models = loadAndPlaceModel(props.path, parent, name)
		instance = models[1]
		if not instance then return false end
	else
		if parent:IsA('DataModel') then
			instance = (parent :: roblox.DataModel):GetService(name)
		else
			instance = createOrFindInstance(name, parent)
		end
	end

	if props.children then
		local allChildrenProcessed = true
		for childName, childProps in pairs(props.children) do
			if not processNode(childProps, childName, instance) then
				allChildrenProcessed = false
			end
		end
		return allChildrenProcessed
	end

	return true
end

local function processStructureJson(dataModel: roblox.DataModel): boolean
	print("Reading manifest from: " .. LIME .. CONFIG.ManifestPath .. RESET)
	local success, manifestJson = shared.protectedCall(function() return fs.readFile(CONFIG.ManifestPath) end, "Failed to read manifest file '" .. CONFIG.ManifestPath .. "'")
	if not success then return false end

	local success2, manifest: shared.Manifest = shared.protectedCall(function() return serde.decode("json", manifestJson) end, "Failed to parse manifest JSON")
	if not success2 then return false end
	print(LIME .. "Manifest parsed successfully." .. RESET)

	local complete = true
	for name, props in pairs(manifest.game) do
		if not processNode(props, name, dataModel) then complete = false end
	end

	print("Finished processing all services")
	return complete
end

--------------------------------------------------------------------------------
-- Rojo Integration Functions
--------------------------------------------------------------------------------
local function mergeRojoTree(target: roblox.Instance, built: roblox.Instance, tree: any)
	for property, value in tree["$properties"] or {} do
		target[property] = if type(value) == "table" then built[property] else value
	end

	for name, childTree in tree do
		if name:sub(1, 1) ~= "$" then
			local source = assert(built:FindFirstChild(name), "Rojo build is missing " .. name)
			local existing = target:FindFirstChild(name)
			if existing and not childTree["$path"] then
				mergeRojoTree(existing, source, childTree)
			else
				if existing then existing:Destroy() end
				source.Parent = target
			end
		end
	end
end

local function integrateRojoScripts(dataModel: roblox.DataModel, configPath: string, temporaryPath: string)
	local config = serde.decode("json", fs.readFile(configPath))
	if configPath == "default.project.json" and not fs.isDir("out") then
		print("Compiling TypeScript for the first build...")
		local compile = process.exec("npm", { "run", "build" }, { shell = true })
		assert(compile.ok, "TypeScript build failed:\n" .. compile.stdout .. compile.stderr)
	end

	print("Building compiled scripts and dependencies with Rojo...")
	local result = process.exec("rojo", { "build", configPath, "--output", temporaryPath })
	assert(result.ok, "Rojo build failed:\n" .. result.stdout .. result.stderr)
	local built = roblox.deserializePlace(fs.readFile(temporaryPath))
	mergeRojoTree(dataModel, built, config.tree)
end

--------------------------------------------------------------------------------
-- Main Function
--------------------------------------------------------------------------------
local function main(): boolean
	print("Starting place build process...")
	local dataModel = roblox.Instance.new("DataModel") :: roblox.DataModel

	print("Processing manifest...")
	local success = processStructureJson(dataModel)
	if not success then return false end

	-- Required for database HTTP requests
	dataModel:GetService("HttpService").HttpEnabled = true

	-- Set up default camera
	print("Updating default camera position...")
	local camera = dataModel.Workspace.CurrentCamera
	if camera then
		camera.Name = "Camera"
		local robloxModule = roblox
		local CFrame = robloxModule.CFrame
		local Vector3 = robloxModule.Vector3
		local fromOrientation = CFrame.fromOrientation
		local rad = math.rad
		camera.Focus = CFrame.new(Vector3.new(104.5, -16379.115, 64))
		camera.CFrame = CFrame.new(Vector3.new(165.52, -16352.801, 108.668)) * fromOrientation(rad(-19.818), rad(52.103), -0)
	end

	local suffix = tostring(os.time()) .. "-" .. tostring(math.random(1, 2 ^ 30))
	local temporaryPath = ".assemble-" .. suffix .. ".rbxl"
	local wrotePlace = shared.protectedCall(function()
		if CONFIG.RojoConfigPath then
			integrateRojoScripts(dataModel, CONFIG.RojoConfigPath, temporaryPath)
			if not omitSigning and CONFIG.RojoConfigPath == "default.project.json" then
				require("./_studioSigning")(dataModel)
			end
		end

		print("Serializing the place...")
		fs.writeFile(temporaryPath, roblox.serializePlace(dataModel))
		fs.move(temporaryPath, CONFIG.OutputPath, true)
	end, "Could not assemble place.rbxl")
	if fs.isFile(temporaryPath) then fs.removeFile(temporaryPath) end
	if not wrotePlace then return false end
	print("Place saved successfully to " .. LIME .. CONFIG.OutputPath .. RESET)

	return #criticalErrors == 0
end

--------------------------------------------------------------------------------
-- Script Execution and Final Report
--------------------------------------------------------------------------------
print("--- Starting Build ---")
local completed, result = shared.protectedCall(main, "Main build function failed unexpectedly")
local buildSuccessful = completed and result

print("\n--- Build Summary ---")
if #missingFiles > 0 then
	print("The following required inputs were missing:")
	for _, file in ipairs(missingFiles) do
		print("  - " .. file)
	end
else
	print(LIME .. "No missing files detected." .. RESET)
end

if #criticalErrors > 0 then
	print("\nCritical errors occurred during build:")
	for i, err in ipairs(criticalErrors) do
		print(string.format("  %d. %s", i, err))
	end
end

if buildSuccessful and #criticalErrors == 0 then
	print("\n" .. LIME .. "Build completed successfully!" .. RESET)
elseif not buildSuccessful then
	print("\nBuild failed due to critical errors.")
else
	print("\nBuild completed with warnings (e.g., missing files, but no critical failures).")
end
print("--- End of Build Summary ---")

if not buildSuccessful or #criticalErrors > 0 then
	process.exit(1)
end
