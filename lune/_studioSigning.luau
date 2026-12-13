local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

return function(place: roblox.DataModel)
	if not fs.isFile(".studio-save-export") then return end

	-- The setup script validates the checkout's public key before the seed crosses this private pipe.
	local result = process.exec("powershell.exe", {
		"-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command",
		[[
			$ErrorActionPreference = "Stop"
			$env:PSModulePath = "$PSHOME\Modules"
			. ./scripts/setup-save-export.ps1 -LocalOnly *> $null
			[Console]::Write($seed)
		]],
	})
	assert(result.ok and #result.stdout == 64 and result.stdout:match("^%x+$"),
		"Local signing key unavailable. Run scripts/setup-save-export.ps1 -LocalOnly from your Windows account.")

	local storage = place:GetService("ServerStorage")
	assert(not storage:FindFirstChild("StudioSaveSigning"), "StudioSaveSigning already exists")
	local signing = roblox.Instance.new("ModuleScript")
	signing.Name = "StudioSaveSigning"
	signing.Source = 'assert(game:GetService("RunService"):IsStudio())\nreturn "' .. result.stdout .. '"'
	signing.Parent = storage
	print("Local export signing enabled. Keep this place private. Use --no-studio-key for a clean build.")
end
