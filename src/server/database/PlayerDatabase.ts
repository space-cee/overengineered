import { Players, RunService } from "@rbxts/services";
import { Db } from "engine/server/Database";
import { Lock } from "engine/shared/fixes/Lock";
import { Objects } from "engine/shared/fixes/Objects";
import { PlayerRank } from "engine/shared/PlayerRank";
import { t } from "engine/shared/t";
import { ExternalDatabase } from "server/database/ExternalDatabase";
import { PlayerConfigUpdater } from "server/PlayerConfigVersioning";
import type { DatabaseBackend } from "engine/server/backend/DatabaseBackend";
import type { ExternalError } from "server/database/ExternalDatabase";
import type { AchievementData } from "shared/AchievementData";

export type PlayerFeature = "lua_circuit";
export type PlayerDatabaseData = {
	readonly purchasedSlots?: number;
	readonly settings?: Partial<PlayerConfig>;
	readonly slots?: readonly SlotMeta[];
	readonly data?: Partial<OePlayerData>;
	readonly features?: readonly PlayerFeature[];
	readonly achievements?: { readonly [k in string]: AchievementData };
};

export const PlayerBanned = t.interface({
	errorCode: t.const("playerBanned"),
	reason: t.string,
	until: t.number.orUndefined(),
});
export type PlayerBanned = t.Type<typeof PlayerBanned>;

export const ServerError = t.interface({
	errorCode: t.string,
	message: t.string.orUndefined(),
});
export type ServerError = t.Type<typeof ServerError>;

// Run config migrations on every load path (datastore read + external/Studio load) or external loads skip them.
const migrateData = (data: PlayerDatabaseData): PlayerDatabaseData => ({
	...data,
	settings: data.settings === undefined ? undefined : PlayerConfigUpdater.update(data.settings),
});

type StudioSlotState = {
	useSpaceCee: boolean;
	readonly profiles: Map<boolean, PlayerDatabaseData>;
	readonly lock: Lock;
};

export class PlayerDatabase {
	private readonly studioSlots = new Map<number, StudioSlotState>();
	private readonly onlinePlayers = new Set<number>();
	private readonly db;

	constructor(private readonly datastore: DatabaseBackend<PlayerDatabaseData, [id: number]>) {
		this.db = new Db<PlayerDatabaseData, PlayerDatabaseData, [id: number]>(
			this.datastore,
			() => ({}),
			migrateData,
			(data) => data,
		);

		Players.PlayerAdded.Connect((plr) => this.onlinePlayers.add(plr.UserId));
		Players.PlayerRemoving.Connect((plr) => {
			this.onlinePlayers.delete(plr.UserId);

			// Roblox Stuido Local Server
			if (plr.UserId <= 0 || this.studioSlots.has(plr.UserId)) return;

			this.db.save([plr.UserId]);
			this.db.free([plr.UserId]);
		});
	}

	notEmpty = (arr: PlayerDatabaseData | undefined): arr is PlayerDatabaseData =>
		arr !== undefined && Objects.size(arr) > 0;

	private getStudioState(userId: number): StudioSlotState | undefined {
		if (!RunService.IsStudio() || userId <= 0) return undefined;
		let state = this.studioSlots.get(userId);
		if (state === undefined) {
			state = { useSpaceCee: PlayerRank.isFounder(userId), profiles: new Map(), lock: new Lock() };
			this.studioSlots.set(userId, state);
		}
		return state;
	}

	getStudioSlotSource(userId: number): boolean | undefined {
		return this.getStudioState(userId)?.useSpaceCee;
	}

	withStudioSlotSource<T>(userId: number, operation: () => T): T {
		const state = this.getStudioState(userId);
		return state === undefined ? operation() : state.lock.execute(operation);
	}

	private getStudioProfile(userId: number, state: StudioSlotState, useSpaceCee: boolean): PlayerDatabaseData {
		const current = state.profiles.get(useSpaceCee);
		if (current !== undefined) return current;

		const data = migrateData(ExternalDatabase.GetPlayer(userId, useSpaceCee) ?? {});
		const profile = state.profiles.get(useSpaceCee) ?? {
			...data,
			settings: { ...data.settings, useSpaceCee },
		};
		state.profiles.set(useSpaceCee, profile);
		return profile;
	}

	selectStudioSlotSource(userId: number, useSpaceCee: boolean): FetchSlotsResponse {
		const state = this.getStudioState(userId);
		if (state === undefined) return { success: false, message: "Database switching is only available in Studio." };

		return state.lock.execute(() => {
			const [ok, profile] = pcall(() => this.getStudioProfile(userId, state, useSpaceCee));
			if (!ok) {
				return {
					success: false,
					message: `Couldn't load slot metadata from ${useSpaceCee ? "Space-Cee" : "Rookie"}.`,
				};
			}

			const settings = state.profiles.get(state.useSpaceCee)?.settings ?? profile.settings;
			state.profiles.set(useSpaceCee, { ...profile, settings: { ...settings, useSpaceCee } });
			state.useSpaceCee = useSpaceCee;
			return { success: true, slots: profile.slots ?? [], purchasedSlots: profile.purchasedSlots ?? 0 };
		});
	}

	get(userId: number): PlayerDatabaseData {
		const studio = this.getStudioState(userId);
		if (studio !== undefined) {
			const useSpaceCee = studio.useSpaceCee;
			const [ok, profile] = pcall(() => this.getStudioProfile(userId, studio, useSpaceCee));
			if (ok) return studio.profiles.get(studio.useSpaceCee) ?? profile;
			$warn(`Couldn't load Studio slot metadata from ${useSpaceCee ? "Space-Cee" : "Rookie"}.`);
			return { settings: { useSpaceCee: studio.useSpaceCee } };
		}
		const db = this.db.get([userId]);
		if (this.notEmpty(db)) return db;
		const external = ExternalDatabase.GetPlayer(userId);
		if (this.notEmpty(external)) {
			const migrated = migrateData(external);
			this.set(userId, migrated);
			return migrated;
		}
		return {};
	}

	set(
		userId: number,
		data: PlayerDatabaseData,
		external?: boolean,
		useSpaceCee = false,
		debug = false,
	): ExternalError | undefined {
		const studio = this.getStudioState(userId);
		if (studio !== undefined) {
			studio.profiles.set(studio.useSpaceCee, {
				...data,
				settings: { ...data.settings, useSpaceCee: studio.useSpaceCee },
			});
			useSpaceCee = studio.useSpaceCee;
		} else {
			this.db.set([userId], data);
		}
		let externalError: ExternalError | undefined;
		if (external) {
			try {
				const result = ExternalDatabase.SetPlayer(userId, data, useSpaceCee, debug);
				if ("error" in result) externalError = result;
			} catch (e) {
				externalError = { err_type: "HTTP", error: tostring(e) };
			}
			if (externalError) {
				$warn(externalError.err_type, externalError.error);
			}
		}

		if (!studio && !this.onlinePlayers.has(userId)) {
			this.db.save([userId]);
		}
		return externalError;
	}
}
