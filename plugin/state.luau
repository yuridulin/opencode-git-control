--!strict
-- Shared plugin environment, per-directory Git state, and SVG / DiffDocument lifecycle.

local git = require("./git")
local graph = require("./graph")

local state = {}

export type MainTab = "graph" | "branches" | "changes"
export type GraphScope = "all" | "current"

export type ActiveDiff = {
	title: string,
	subtitle: string,
	path: string,
	binary: boolean,
	error: string?,
	doc: DiffDocument?,
}

export type RepoState = {
	dir: string,
	loaded: boolean,
	loading: boolean,
	busy: boolean,
	busyLabel: string?,
	refreshSeq: number,
	showSeq: number,
	diffSeq: number,
	status: git.GitStatus,
	branches: git.GitBranches,
	commits: { git.GitLogEntry },
	hasMore: boolean,
	layout: graph.GraphLayout,
	graphVersion: number,
	svgImages: { [string]: ImageId },
	selectedHash: string?,
	shownCommit: git.GitCommitShow?,
	loadingCommit: boolean,
	selectedFileKey: string?,
	activeDiff: ActiveDiff?,
	loadingDiff: boolean,
	amend: boolean,
	expandedGroups: { [string]: boolean },
	collapsedDirs: { [string]: boolean },
}

export type Env = {
	I18n: I18nService,
	Sessions: SessionsService,
	Layout: LayoutService,
	Process: ProcessService,
	Diff: DiffService,
	Dialog: DialogService,
	Menu: MenuService,
	Toast: ToastService,
	Theme: ThemeService,
	Images: ImagesService,
	System: SystemService,
	Workspace: WorkspaceService,
	Changed: ScriptSignal<()>,
	CommitEditor: Editor,
	FilterEditor: Editor,
	TabStore: StoreValue<MainTab>,
	DiffModeStore: StoreValue<DiffMode>,
	DiffExpandStore: StoreValue<boolean>,
	GraphScopeStore: StoreValue<GraphScope>,
	GraphSplitStore: StoreValue<number>,
	DiffSplitStore: StoreValue<number>,
	ChangesTreeStore: StoreValue<boolean>,
	Repos: { [string]: RepoState },
}

local function emptyStatus(): git.GitStatus
	return {
		repo = false,
		branch = nil,
		detached = false,
		upstream = nil,
		ahead = 0,
		behind = 0,
		merging = false,
		changes = {},
	}
end

local function emptyBranches(): git.GitBranches
	return {
		current = nil,
		detached = false,
		head = nil,
		locals = {},
		remotes = {},
		remoteNames = {},
	}
end

function state.getRepo(env: Env, dir: string): RepoState
	local existing = env.Repos[dir]
	if existing then
		return existing
	end
	local created: RepoState = {
		dir = dir,
		loaded = false,
		loading = false,
		busy = false,
		busyLabel = nil,
		refreshSeq = 0,
		showSeq = 0,
		diffSeq = 0,
		status = emptyStatus(),
		branches = emptyBranches(),
		commits = {},
		hasMore = false,
		layout = { rows = {}, maxLanes = 1 },
		graphVersion = 0,
		svgImages = {},
		selectedHash = nil,
		shownCommit = nil,
		loadingCommit = false,
		selectedFileKey = nil,
		activeDiff = nil,
		loadingDiff = false,
		amend = false,
		expandedGroups = { locals = true },
		collapsedDirs = {},
	}
	env.Repos[dir] = created
	return created
end

function state.releaseSvgs(env: Env, repo: RepoState)
	for key, img in repo.svgImages do
		env.Images:Release(img)
		repo.svgImages[key] = nil
	end
end

function state.closeDiff(repo: RepoState)
	if repo.activeDiff and repo.activeDiff.doc then
		repo.activeDiff.doc:Close()
	end
	repo.activeDiff = nil
	repo.selectedFileKey = nil
	repo.loadingDiff = false
end

function state.rowSvgImage(env: Env, repo: RepoState, rowIndex: number, isDark: boolean): ImageId?
	local row = repo.layout.rows[rowIndex]
	if row == nil then
		return nil
	end
	local scheme = if isDark then "d" else "l"
	local cacheKey = `{repo.graphVersion}:{scheme}:{rowIndex}`
	local cached = repo.svgImages[cacheKey]
	if cached then
		return cached
	end
	local width = graph.width(repo.layout.maxLanes)
	local palette = graph.palette(isDark)
	local bgHex = string.sub(env.Theme:Resolve("bg-base"), 1, 7)
	local svg = graph.rowSvg(row, width, graph.ROW_HEIGHT, palette, bgHex)
	local img = env.Images:FromSvg(svg)
	if img then
		repo.svgImages[cacheKey] = img
	end
	return img
end

function state.notify(env: Env)
	env.Changed:Fire()
end

function state.dispose(env: Env)
	for _, repo in env.Repos do
		state.releaseSvgs(env, repo)
		state.closeDiff(repo)
	end
end

function state.formatRelativeDate(env: Env, timestampMs: number): string
	if timestampMs <= 0 then
		return ""
	end
	local now = env.System:Now()
	local diffSec = math.floor((now - timestampMs) / 1000)
	if diffSec < 0 then
		return env.I18n:Date(timestampMs, "monthDay")
	elseif diffSec < 60 then
		return env.I18n:RelativeTime(-math.max(1, diffSec), "second")
	elseif diffSec < 3600 then
		return env.I18n:RelativeTime(-math.floor(diffSec / 60), "minute")
	elseif diffSec < 86400 then
		return env.I18n:RelativeTime(-math.floor(diffSec / 3600), "hour")
	elseif diffSec < 86400 * 14 then
		return env.I18n:RelativeTime(-math.floor(diffSec / 86400), "day")
	end
	return env.I18n:Date(timestampMs, "monthDayYear")
end

function state.splitPath(fullPath: string): (string, string)
	local idx: number? = nil
	local pos = 1
	while true do
		local found = string.find(fullPath, "/", pos, true)
		if not found then
			break
		end
		idx = found
		pos = found + 1
	end
	if idx == nil then
		return fullPath, ""
	end
	return string.sub(fullPath, idx + 1), string.sub(fullPath, 1, idx - 1)
end

return state
