/** Copy into a theme project for editor completion. Provided by the host at runtime. */
interface WhaleAppInfo {
  version: string;
  sdkVersion: string;
  platform: 'windows' | 'linux' | 'macos';
}
interface WhaleRuntimeStatus {
  running: boolean;
  ready: boolean;
  bridgeConnected: boolean;
  wechatConnected: boolean;
  uptimeSeconds: number;
  busy: boolean;
}
interface WhaleSettingsSnapshot {
  theme: 'dark' | 'light';
  monet: boolean;
  textHalo: boolean;
  backdropOpacity: number;
  surfaceOpacity: number;
}
interface WhaleStorageChange {
  revision: number;
  operation: 'set' | 'remove' | 'clear';
  key?: string;
  keys?: ReadonlyArray<string>;
}
interface WhaleStickerStatus {
  enabled: boolean;
  total: number;
  categories: ReadonlyArray<Readonly<{id: string; label: string; count: number}>>;
}
interface WhaleSticker { id: string; category: string; label: string; tags: ReadonlyArray<string>; }
interface WhaleDiagnosticsSummary {
  running: boolean; ready: boolean; bridgeConnected: boolean; wechatConnected: boolean;
  uptimeSeconds: number; hasError: boolean;
  counters: Readonly<{received: number; replied: number; sent: number; failed: number}>;
  bridge: Readonly<{uiaReady: boolean; listenerReady: boolean; lastSeenSeconds: number}>;
}
interface WhaleInstalledPlugin { id: string; name: string; version: string; kind: 'theme' | 'plugin'; enabled: boolean; }
interface WhaleReminder {
  id: string;
  chatId?: string;
  text?: string;
  dueAt?: number;
  status?: string;
}
type WhalePage = 'status' | 'persona' | 'stickers' | 'voice' | 'moments' |
  'reminders' | 'bridge' | 'diagnostics' | 'plugins' | 'themes' | 'settings';
interface WhaleNavigationState { page: WhalePage; }
interface WhaleThemeSDK {
  ready(): Promise<WhaleAppInfo>;
  readonly theme: { ready(): Promise<null> };
  readonly app: { getInfo(): Promise<WhaleAppInfo> };
  readonly runtime: { getStatus(): Promise<WhaleRuntimeStatus>;
    start(): Promise<null>; stop(): Promise<null>; restart(): Promise<null> };
  readonly storage: { get(key: string): Promise<unknown>;
    set(key: string, value: unknown): Promise<null>;
    remove(key: string): Promise<null>; clear(): Promise<null> };
  readonly capabilities: {
    get(): Promise<{runtimeRead: true; runtimeEvents: true; nativeNavigation: true;
      themeNavigation: true; navigationEvents: true;
      runtimeControl: boolean; storage: boolean; window: boolean;
      settingsRead: boolean; settingsWrite: boolean;
      personaRead: boolean; personaWrite: boolean;
      remindersRead: boolean; remindersWrite: boolean;
      voiceRead: boolean;
      voiceWrite: boolean;
      momentsRead: boolean;
      momentsWrite: boolean;
      personaContentRead: boolean;
      personaContentWrite: boolean;
      bridgeRead: boolean;
      reminderSettingsRead: boolean;
      reminderSettingsWrite: boolean;
      personaPresetsRead: boolean; personaPresetsWrite: boolean; bridgeControl: boolean; momentsContentRead: boolean;
      stickersRead: boolean; stickersWrite: boolean; diagnosticsRead: boolean; pluginsRead: boolean}>;
  };
  readonly navigation: { getCurrent(): Promise<Readonly<WhaleNavigationState>>;
    navigate(page: WhalePage): Promise<null>;
    openNative(page: WhalePage): Promise<null> };
  readonly voice: {providers(): Promise<Array<{id: string; name: string; supported: boolean}>>; models(provider: string): Promise<Array<{id: string; name: string}>>; voices(provider: string, model: string): Promise<Array<{id: string; name: string}>>; getStatus(): Promise<{supported: boolean; enabled: boolean; provider: string; hasError: boolean}>;
    getSettings(): Promise<Record<string, unknown>>;
    update(patch: {enabled?: boolean; privateChats?: boolean; groups?: boolean; probability?: number; timeout?: number; speed?: number; provider?: string; model?: string; voice?: string}): Promise<Record<string, unknown>>};
  readonly moments: {list(options?: {limit?: number}): Promise<Array<{id: string; text: string; time: string; author: string}>>; getSettings(): Promise<Record<string, unknown>>;
    update(patch: {featureEnabled?: boolean; enabled?: boolean; withImage?: boolean; interval?: number; maxPerDay?: number}): Promise<Record<string, unknown>>};
  readonly bridge: {restart(): Promise<null>; getStatus(): Promise<{connected: boolean; wechatConnected: boolean; uiaReady: boolean; listenerReady: boolean; lastSeenSeconds: number; accountIssue: boolean}>};
  readonly persona: {presets: {list(): Promise<Array<{id: string; name: string; source?: string}>>; create(name: string, expectedSourcePreset: string): Promise<{id: string; name: string}>; rename(id: string, name: string): Promise<{id: string; name: string}>; delete(id: string): Promise<null>}; get(): Promise<Record<string, unknown>>;
    update(patch: {name?: string; job?: string; personality?: string; appearance?: string; background?: string; customPrompt?: string; age?: number; privateMaxChars?: number; groupMaxChars?: number; maxBubbles?: number; historyTurns?: number; groupHistoryTurns?: number; emojiChance?: number}, expectedSourcePreset: string): Promise<null>;
 list(): Promise<Array<{id: string; name: string}>>;
    select(id: string): Promise<null> };
  readonly reminders: {getSettings(): Promise<{enabled: boolean; maxPerDay: number; quietAfterMinutes: number}>;
    updateSettings(patch: {enabled?: boolean; maxPerDay?: number; quietAfterMinutes?: number}): Promise<null>;
    list(options?: {limit?: number}): Promise<ReadonlyArray<Readonly<WhaleReminder>>>;
    create(reminder: {chatId: string; text: string; dueAt: number;
      chatType?: 'private' | 'group'}): Promise<Readonly<{
        id: string; dueAt: number; status: string}>>;
    cancel(id: string): Promise<null>;
  };
  readonly stickers: { getStatus(): Promise<Readonly<WhaleStickerStatus>>;
    list(options?: {limit?: number; category?: string}): Promise<ReadonlyArray<Readonly<WhaleSticker>>>;
    rescan(): Promise<null> };
  readonly diagnostics: {summary(): Promise<Readonly<WhaleDiagnosticsSummary>>};
  readonly plugins: {list(options?: {limit?: number}): Promise<ReadonlyArray<Readonly<WhaleInstalledPlugin>>>};
  readonly window: { minimize(): Promise<null>; maximize(): Promise<null>; restore(): Promise<null> };
  readonly settings: { get(): Promise<Record<string, unknown>>;
    update(patch: {theme?: 'dark' | 'light'; monet?: boolean; textHalo?: boolean;
      backdropOpacity?: number; surfaceOpacity?: number}): Promise<Record<string, unknown>> };
  readonly events: {
    on(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): () => void;
    on(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): () => void;
    on(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): () => void;
    on(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): () => void;
    off(name: 'runtime.changed', listener: (status: Readonly<WhaleRuntimeStatus>) => void): void;
    off(name: 'settings.changed', listener: (settings: Readonly<WhaleSettingsSnapshot>) => void): void;
    off(name: 'storage.changed', listener: (change: Readonly<WhaleStorageChange>) => void): void;
    off(name: 'navigation.changed', listener: (state: Readonly<WhaleNavigationState>) => void): void;
  };
}
declare const whale: WhaleThemeSDK;
interface Window { readonly whale: WhaleThemeSDK; }
