--!strict
-- Commit graph lane layout (VS Code Git Graph style) and per-row vector SVG generator.

local git = require("./git")

local graph = {}

export type GraphEdge = {
	fromLane: number,
	toLane: number,
	color: number,
}

export type GraphRow = {
	lane: number,
	color: number,
	isHead: boolean,
	isMerge: boolean,
	maxLane: number,
	topEdges: { GraphEdge },
	bottomEdges: { GraphEdge },
}

export type GraphLayout = {
	rows: { GraphRow },
	maxLanes: number,
}

type LaneSlot = {
	hash: string,
	color: number,
}

graph.ROW_HEIGHT = 26
graph.LANE_WIDTH = 14
graph.PAD_X = 8

local DARK_PALETTE: { string } = {
	"#4da6ff", -- blue
	"#3fb950", -- green
	"#d29922", -- amber
	"#bc8cff", -- purple
	"#ff7b72", -- coral
	"#39c5cf", -- cyan
	"#f778ba", -- pink
	"#ffa657", -- orange
}

local LIGHT_PALETTE: { string } = {
	"#0969da", -- blue
	"#1a7f37", -- green
	"#9a6700", -- amber
	"#8250df", -- purple
	"#cf222e", -- red
	"#0e7c86", -- teal
	"#bf3989", -- magenta
	"#bc4c00", -- orange
}

function graph.palette(isDark: boolean): { string }
	return if isDark then DARK_PALETTE else LIGHT_PALETTE
end

local function trimTrailingNils(slots: { LaneSlot? }, len: number): number
	local n = len
	while n > 0 and slots[n] == nil do
		n -= 1
	end
	return n
end

function graph.layout(entries: { git.GitLogEntry }): GraphLayout
	local active: { LaneSlot? } = {}
	local activeLen = 0
	local nextColor = 0
	local rows: { GraphRow } = {}
	local maxLanes = 1

	local function allocColor(): number
		local c = (nextColor % #DARK_PALETTE) + 1
		nextColor += 1
		return c
	end

	for _, entry in entries do
		-- Find all active lanes pointing to this commit.
		local matchedLanes: { number } = {}
		for lane = 1, activeLen do
			local slot = active[lane]
			if slot and slot.hash == entry.hash then
				table.insert(matchedLanes, lane)
			end
		end

		local commitLane: number
		local commitColor: number
		local topEdges: { GraphEdge } = {}

		if #matchedLanes > 0 then
			commitLane = matchedLanes[1]
			local firstSlot = active[commitLane] :: LaneSlot
			commitColor = firstSlot.color
			-- All matched lanes enter from top and converge to commitLane.
			for _, ml in matchedLanes do
				local s = active[ml] :: LaneSlot
				table.insert(topEdges, { fromLane = ml, toLane = commitLane, color = s.color })
			end
		else
			-- New branch tip (not referenced as parent of any newer commit).
			commitLane = 0
			for lane = 1, activeLen do
				if active[lane] == nil then
					commitLane = lane
					break
				end
			end
			if commitLane == 0 then
				commitLane = activeLen + 1
				activeLen = commitLane
			end
			commitColor = allocColor()
		end

		-- Non-matched lanes pass straight into the middle of this row.
		local passThrough: { { lane: number, slot: LaneSlot } } = {}
		for lane = 1, activeLen do
			local slot = active[lane]
			if slot and slot.hash ~= entry.hash then
				table.insert(topEdges, { fromLane = lane, toLane = lane, color = slot.color })
				table.insert(passThrough, { lane = lane, slot = slot })
			end
		end

		-- Build next active lane array after placing this commit's parents.
		local nextActive: { LaneSlot? } = {}
		local nextLen = 0

		local function placeAt(idx: number, slot: LaneSlot)
			nextActive[idx] = slot
			if idx > nextLen then
				nextLen = idx
			end
		end

		local function findHashInNext(h: string): number?
			for idx = 1, nextLen do
				local s = nextActive[idx]
				if s and s.hash == h then
					return idx
				end
			end
			return nil
		end

		-- Keep pass-through lanes in their current lane first (compact later if needed? Keeping lane avoids zigzag!).
		local bottomEdges: { GraphEdge } = {}
		for _, pt in passThrough do
			placeAt(pt.lane, pt.slot)
			table.insert(bottomEdges, { fromLane = pt.lane, toLane = pt.lane, color = pt.slot.color })
		end

		-- Place parents.
		local parents = entry.parents
		if #parents >= 1 then
			local firstParent = parents[1]
			local existing = findHashInNext(firstParent)
			if existing then
				-- Converge to already-tracked parent lane.
				table.insert(bottomEdges, { fromLane = commitLane, toLane = existing, color = commitColor })
			else
				placeAt(commitLane, { hash = firstParent, color = commitColor })
				table.insert(bottomEdges, { fromLane = commitLane, toLane = commitLane, color = commitColor })
			end

			for pIdx = 2, #parents do
				local parentHash = parents[pIdx]
				local targetLane = findHashInNext(parentHash)
				if targetLane then
					local targetSlot = nextActive[targetLane] :: LaneSlot
					table.insert(bottomEdges, { fromLane = commitLane, toLane = targetLane, color = targetSlot.color })
				else
					-- Find first free lane in nextActive.
					local freeLane = 0
					for idx = 1, nextLen do
						if nextActive[idx] == nil then
							freeLane = idx
							break
						end
					end
					if freeLane == 0 then
						freeLane = nextLen + 1
					end
					local branchColor = allocColor()
					placeAt(freeLane, { hash = parentHash, color = branchColor })
					table.insert(bottomEdges, { fromLane = commitLane, toLane = freeLane, color = branchColor })
				end
			end
		end

		local rowMax = math.max(commitLane, activeLen, nextLen, 1)
		if rowMax > maxLanes then
			maxLanes = rowMax
		end

		table.insert(rows, {
			lane = commitLane,
			color = commitColor,
			isHead = entry.isHead,
			isMerge = #parents > 1,
			maxLane = rowMax,
			topEdges = topEdges,
			bottomEdges = bottomEdges,
		})

		active = nextActive
		activeLen = trimTrailingNils(nextActive, nextLen)
	end

	return {
		rows = rows,
		maxLanes = maxLanes,
	}
end

function graph.width(maxLanes: number): number
	local capped = math.clamp(maxLanes, 1, 14)
	return graph.PAD_X * 2 + capped * graph.LANE_WIDTH
end

local function laneX(lane: number): number
	return graph.PAD_X + (lane - 1) * graph.LANE_WIDTH + graph.LANE_WIDTH * 0.5
end

local function edgePath(x1: number, y1: number, x2: number, y2: number, colorHex: string): string
	if x1 == x2 then
		return `<path d="M {x1} {y1} L {x2} {y2}" fill="none" stroke="{colorHex}" stroke-width="1.8" stroke-linecap="round"/>`
	end
	local mid = (y1 + y2) * 0.5
	return `<path d="M {x1} {y1} C {x1} {mid}, {x2} {mid}, {x2} {y2}" fill="none" stroke="{colorHex}" stroke-width="1.8" stroke-linecap="round"/>`
end

function graph.rowSvg(row: GraphRow, width: number, height: number, palette: { string }, bgHex: string): string
	local midY = height * 0.5
	local parts: { string } = {
		`<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">`,
	}

	for _, e in row.topEdges do
		local c = palette[((e.color - 1) % #palette) + 1]
		table.insert(parts, edgePath(laneX(e.fromLane), 0, laneX(e.toLane), midY, c))
	end
	for _, e in row.bottomEdges do
		local c = palette[((e.color - 1) % #palette) + 1]
		table.insert(parts, edgePath(laneX(e.fromLane), midY, laneX(e.toLane), height, c))
	end

	local cx = laneX(row.lane)
	local dotColor = palette[((row.color - 1) % #palette) + 1]
	if row.isHead then
		table.insert(parts, `<circle cx="{cx}" cy="{midY}" r="5.5" fill="{bgHex}" stroke="{dotColor}" stroke-width="1.8"/>`)
		table.insert(parts, `<circle cx="{cx}" cy="{midY}" r="2.8" fill="{dotColor}"/>`)
	elseif row.isMerge then
		table.insert(parts, `<circle cx="{cx}" cy="{midY}" r="4.0" fill="{bgHex}" stroke="{dotColor}" stroke-width="2.0"/>`)
	else
		table.insert(parts, `<circle cx="{cx}" cy="{midY}" r="3.6" fill="{dotColor}"/>`)
	end

	table.insert(parts, "</svg>")
	return table.concat(parts)
end

return graph
