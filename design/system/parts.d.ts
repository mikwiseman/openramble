// The parts as plain functions: each gives an HTMLElement of the shipping
// window. Put them inside an element with the class "window is-part".
// In the app itself import them from apps/desktop/ui/window instead.

type Act = (button: HTMLButtonElement, event: Event) => void;
/** One line of a menu. `null` among the items is a rule. */
interface MenuItem { label: string; act?: () => void; isChosen?: boolean; hint?: string; keys?: string; isDanger?: boolean; isDisabled?: boolean }
interface Choice { id: string; label: string; hint?: string }

export interface PillProps {
  /** One or two words. Without it the pill is round and `title` is its name. */
  label?: string;
  title?: string;
  /** A sign: "il-…" drawn, "ic-…" filled. */
  icon?: string;
  /** ink: the one thing a page is for. */
  kind?: "ink" | "soft" | "quiet";
  isLarge?: boolean;
  isDanger?: boolean;
  isDisabled?: boolean;
  act?: Act;
}
export interface ChangeWordProps { value: string; name: string; items: () => (MenuItem | null)[]; isDisabled?: boolean }
export interface ChoiceWordProps { name: string; options: Choice[]; choice: string; choose: (id: string) => void }
export interface TextTabsProps { name: string; options: Choice[]; choice: string; choose: (id: string) => void; isSmall?: boolean }
export interface SwitchRowProps { id: string; title: string; hint?: string; isOn: boolean; turn: (isOn: boolean) => void; isDisabled?: boolean }
export interface SettingRowProps { id?: string; title: string; hint?: string | Node; control?: Node | Node[] }
export interface FieldProps { name: string; placeholder?: string; value?: string }
/** Menu(anchor, items, { name }) */
export interface MenuProps { anchor: Element; items: (MenuItem | null)[]; name: string }
/** Question(anchor, { title, text, yes, act }) */
export interface QuestionProps { title: string; text?: string | string[]; yes: string; no?: string; isDanger?: boolean; act: () => void }
/** KeyCap("right Ctrl") */
export interface KeyCapProps { name: string }
/** Note("One sentence.", { control }) */
export interface NoteProps { text: string; icon?: "need" | "done"; control?: Node }
/** Progress(name).fill(0.4, isStalled) */
export interface ProgressProps { name: string }
/** The kinds are in needs.mjs. */
export interface NeedCardProps { kind: "microphone" | "model" | "newerModel" | "keyStopped" | "voiceModel" | "voice" | "notPasted" | "file" | "noKey"; state?: string }
export interface ReedsProps { size?: "stage" | "capsule"; phase?: "resting" | "listening" | "paused" | "writing" }
export interface VoiceLineProps { seconds?: number; height?: number; played?: number | null; room?: number }
/** Window(page): the whole window, such as { name: "settings" }. */
export interface WindowProps { name?: "home" | "dictionary" | "settings" | "live" | "year" | "voice" | "guide"; said?: number | number[]; recording?: number }
