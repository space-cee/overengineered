import { Component } from "engine/shared/component/Component";
import { PlayerRank } from "engine/shared/PlayerRank";
import { ExternalDatabase } from "server/database/ExternalDatabase";
import { BlocksSerializer } from "shared/building/BlocksSerializer";
import { SlotsMeta } from "shared/SlotsMeta";
import type { PlayerDatabase } from "server/database/PlayerDatabase";
import type { SlotDatabase } from "server/database/SlotDatabase";
import type { PlayerId } from "server/PlayerId";
import type { BuildingPlot } from "shared/building/BuildingPlot";
import type { PlayerDataStorageRemotesSlots } from "shared/remotes/PlayerDataRemotes";

export interface SlotHistoryLoader {
	readonly loadSlotHistory: (
		selv: ServerSlotRequestController,
		{ index }: PlayerLoadSlotRequest,
	) => LoadSlotHistoryResponse;
	readonly loadSlotFromHistory: (
		selv: ServerSlotRequestController,
		{ databaseId, historyId }: PlayerLoadSlotFromHistoryRequest,
	) => LoadSlotResponse;
}

@injectable
export class ServerSlotRequestController extends Component {
	constructor(
		@inject readonly playerId: PlayerId,
		@inject slotRemotes: PlayerDataStorageRemotesSlots,
		@inject readonly blocks: BuildingPlot,

		@inject readonly blockList: BlockList,
		@inject readonly players: PlayerDatabase,
		@inject readonly slots: SlotDatabase,
	) {
		super();

		this.onInject(() => {
			const loader: SlotHistoryLoader = this.getDI().tryResolve<SlotHistoryLoader>() ?? {
				loadSlotHistory: () => ({ success: false, message: "Unavailable" }),
				loadSlotFromHistory: () => ({ success: false, message: "Unavailable" }),
			};

			slotRemotes.loadHistory.subscribe((p, arg) => loader.loadSlotHistory(this, arg));
			slotRemotes.loadFromHistory.subscribe((p, arg) => loader.loadSlotFromHistory(this, arg));
		});

		slotRemotes.load.subscribe((_player, arg) =>
			this.players.withStudioSlotSource(this.playerId, () => this.loadSlot(arg)),
		);
		slotRemotes.save.subscribe((player, arg) =>
			this.players.withStudioSlotSource(this.playerId, () => this.saveSlot(player, arg)),
		);
		slotRemotes.delete.subscribe((_player, arg) =>
			this.players.withStudioSlotSource(this.playerId, () => this.deleteSlot(arg)),
		);
	}

	private saveSlot(player: Player, request: PlayerSaveSlotRequest): SaveSlotResponse {
		const adminOverwrite =
			SlotsMeta.isAdminOverwritable(request.index) && (PlayerRank.isDev(player) || PlayerRank.isMod(player));
		if (SlotsMeta.isReadonly(request.index) && !adminOverwrite) {
			throw `Slot is readonly while saving ${this.playerId} ${request.index}`;
		}

		$log(`Saving ${this.playerId}'s slot ${request.index}`);

		let output: ResponseResult<SaveSlotResponse> | undefined;
		let externalError: string | undefined;
		const currentMeta = this.players.get(this.playerId).slots ?? [];
		const isAdmin = PlayerRank.isDev(player) || PlayerRank.isMod(player);
		const adminOverride = isAdmin && player.UserId !== this.playerId;
		const useExternal = request.external && (PlayerRank.isDev(player) || adminOverride);
		const useSpaceCee = this.players.getStudioSlotSource(this.playerId) ?? request.useSpaceCee;
		if (!request.save && !currentMeta.any((c) => c.index === request.index)) {
			// new slot creation

			this.slots.setBlocks(this.playerId, request.index, undefined, adminOverride);
			output = { blocks: 0 };
		} else if (request.save) {
			const blocks = BlocksSerializer.serializeToObject(this.blocks);
			this.slots.setBlocks(this.playerId, request.index, blocks, adminOverride);
			output = { blocks: blocks.blocks.size() };

			if (useExternal) {
				try {
					const result = ExternalDatabase.SaveSlot(
						this.playerId,
						{
							index: request.index,
							blocks: BlocksSerializer.objectToJson(blocks),
						},
						useSpaceCee,
						isAdmin,
					);
					if ("error" in result) externalError = result.error;
				} catch (e) {
					externalError = tostring(e);
				}
			}
		}

		const metaError = this.slots.updateMeta(
			this.playerId,
			request.index,
			(meta) => {
				const get = SlotsMeta.get(meta, request.index);
				return SlotsMeta.withSlot(meta, request.index, {
					name: request.name ?? get.name,
					color: request.color ?? get.color,
					touchControls: request.touchControls ?? get.touchControls,
					order: request.order ?? get.order,
				});
			},
			useExternal && externalError === undefined,
			useSpaceCee,
			adminOverride,
			isAdmin,
		);
		if (metaError) externalError = metaError.error;

		return {
			success: true,
			blocks: output?.blocks,
			externalError,
		};
	}
	private deleteSlot(request: PlayerDeleteSlotRequest): Response {
		if (SlotsMeta.isReadonly(request.index) && !SlotsMeta.isTestSlot(request.index)) {
			throw `Slot is readonly while deleting ${this.playerId} ${request.index}`;
		}

		$log(`Deleting ${this.playerId}'s slot ${request.index}`);
		this.slots.delete(this.playerId, request.index);

		return { success: true };
	}

	private loadSlot({ index, useSpaceCee }: PlayerLoadSlotRequest): LoadSlotResponse {
		return this.forceLoadSlot(this.playerId, index, this.players.getStudioSlotSource(this.playerId) ?? useSpaceCee);
	}
	private forceLoadSlot(userid: number, index: number, useSpaceCee = false): LoadSlotResponse {
		const start = os.clock();
		let blocks = this.slots.getBlocksForLoad(userid, index);
		if (blocks === undefined) {
			const [ok, external] = pcall(() => ExternalDatabase.GetSave([userid, index], useSpaceCee));
			if (!ok || external === undefined) {
				return {
					success: false,
					message: `Couldn't load the slot from ${useSpaceCee ? "Space-Cee" : "Rookie"}.`,
				};
			}
			blocks = external;
		}

		this.blocks.deleteOperation.execute("all");
		if (blocks.blocks.size() === 0) return { success: true, isEmpty: true };

		$log(`Loading ${userid}'s slot ${index}`);
		const dblocks = BlocksSerializer.deserializeFromObject(blocks, this.blocks, this.blockList);
		$log(`Loaded ${userid} slot ${index} in ${os.clock() - start}`);

		return { success: true, isEmpty: dblocks === 0 };
	}
}
