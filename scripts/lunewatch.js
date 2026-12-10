const fs = require("fs");
const chokidar = require("chokidar");
const { exec } = require("child_process");
const path = "./place.rbxl";

let exporting = false;
let exportPending = false;

function runCommand() {
	if (exporting) {
		exportPending = true;
		return;
	}
	exporting = true;
	console.log("[watcher] Detected change. Running: lune run savechanges");
	exec("lune run savechanges", (error, stdout, stderr) => {
		if (error) {
			console.error(`[watcher] Error: ${error.message}`);
		}
		if (stderr) {
			console.error(`[watcher] Stderr: ${stderr}`);
		}
		if (stdout) console.log(`[watcher] Output:\n${stdout}`);
		exporting = false;
		if (exportPending) {
			exportPending = false;
			runCommand();
		}
	});
}

function startWatching() {
	const watcher = chokidar.watch(path, {
		persistent: true,
		ignoreInitial: true,
		awaitWriteFinish: { stabilityThreshold: 500, pollInterval: 100 },
	});

	watcher.on("change", runCommand);
	watcher.on("add", runCommand);

	console.log("[watcher] Started the watcher for place.rbxl");
}

function waitForFile() {
	if (fs.existsSync(path)) {
		console.log("[watcher] place.rbxl already exists. Waiting for next change...");
		startWatching();
		return;
	}

	console.log("[watcher] place.rbxl not found. Waiting for it to be created...");

	const interval = setInterval(() => {
		if (fs.existsSync(path)) {
			if (!fileCreated) {
				fileCreated = true;
				console.log("[watcher] place.rbxl created (initial). Skipping command...");
				startWatching();
			}
			clearInterval(interval);
		}
	}, 500);
}

waitForFile();
