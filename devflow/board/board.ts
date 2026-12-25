// The board the dev flow talks to, as an interface: what board.ts, hook.ts, connect.ts and mcp.ts
// use of it, and nothing of any one board's API. An adapter implements it (plane.ts is Plane's);
// spec.ts's boardOf picks the adapter by the repository's `board.kind`. A board with other words
// (GitHub Projects' items and statuses) maps them to these: a project holds states, a
// state a group, an issue a state and a priority, a module (an app)
// issues.

export interface Named { id: string; name: string }
export interface State extends Named { group: string; color: string; /** The state new issues start in. */ default?: boolean }
export interface Issue {
  id: string;
  name: string;
  sequence_id: number;
  state: string;
  priority: string;
  /** When the issue last changed: how long it has held its state, near enough. */
  updated_at?: string;
  /** When the issue was made (ISO). */
  created_at?: string;
  /** When it last reached a completed state (ISO); a board may rewrite it on a later move within the group. */
  completed_at?: string;
  description_html?: string;
  module_ids?: string[];
  labels?: string[];
  /** The id of the issue this one is a child of (a design's umbrella), when the board has the link. */
  parent?: string | null;
  project?: string;
}
export interface Cycle extends Named { start_date: string | null; end_date: string | null }
export interface Member { id: string; display_name?: string; email?: string }
/** What an issue is made with: its title, a description in HTML, a priority in the board's own word, a state's id and labels' ids, and the id of the umbrella it is a child of, when it has one. */
export interface NewIssue { name: string; description_html: string; priority: string; state: string; labels: string[]; parent?: string }

/** A comment as a board answers it: its HTML (or Markdown) and when it was made (ISO). */
export interface Comment {
  html: string;
  at: string;
}

export interface Board {
  /** Whether an issue can be made a child of another (NewIssue.parent). */
  readonly parents?: boolean;
  /** The signed-in member: whoever the token is. */
  me(): Promise<Member>;
  /** The project's members. */
  members(project: string): Promise<Member[]>;

  projects(): Promise<(Named & { identifier: string })[]>;
  createProject(name: string, identifier: string): Promise<Named>;
  /** Turns on what the flow needs of a project: cycles (no longer read: there are no sprints) and modules (apps). */
  enableFeatures(project: string): Promise<void>;

  states(project: string): Promise<State[]>;
  createState(project: string, s: { name: string; group: string; color: string; description?: string }): Promise<unknown>;
  updateState(project: string, id: string, fields: Record<string, unknown>): Promise<unknown>;
  /** The state new issues start in. */
  setDefaultState(project: string, id: string): Promise<unknown>;

  labels(project: string): Promise<Named[]>;
  createLabel(project: string, name: string, color: string): Promise<Named>;

  modules(project: string): Promise<Named[]>;
  createModule(project: string, name: string, description: string): Promise<Named>;
  addToModule(project: string, module: string, issues: string[]): Promise<unknown>;
  /** Each issue's modules, by name. */
  modulesByIssue(project: string): Promise<Map<string, string[]>>;

  cycles(project: string): Promise<Cycle[]>;
  createCycle(project: string, name: string, start: string, end: string, owner: string): Promise<Cycle>;
  /** A cycle's issues: id, name, sequence_id, state and priority at least. */
  cycleIssues(project: string, cycle: string): Promise<Issue[]>;
  addToCycle(project: string, cycle: string, issues: string[]): Promise<unknown>;
  removeFromCycle(project: string, cycle: string, issue: string): Promise<unknown>;
  /** Moves a cycle's end (a board whose cycles never close, as GitHub's iterations, has none). */
  setCycleEnd?(project: string, cycle: string, end: string): Promise<unknown>;

  /** An issue's moves between states, `to` the state's id and `at` when (ISO), `from` the state it left when the board says (null: it does not), in any order: what
   * says when it became Ready (flow.js readySince). A board that cannot say leaves it out, and the
   * queue falls back to when the issue was made. */
  stateMoves?(project: string, id: string): Promise<{ to: string; at: string; from?: string | null }[]>;

  /** The project's issues; `light`, only id, name, sequence_id, state and priority (the board's
   * verbs read no more, and a board may answer that much faster). */
  issues(project: string, light?: boolean): Promise<Issue[]>;
  /** An issue by its key, PRONTO-123. */
  issue(key: string): Promise<Issue>;
  createIssue(project: string, fields: NewIssue): Promise<Issue>;
  /** Moves an issue to a state, by the state's id. */
  moveIssue(project: string, id: string, state: string): Promise<Issue>;
  /** Replaces an issue's labels, by the labels' ids; a board that cannot leaves it out. */
  setLabels?(project: string, id: string, labels: string[]): Promise<unknown>;
  /** Replaces an issue's description (HTML). */
  describe(project: string, id: string, html: string): Promise<Issue>;
  comment(project: string, id: string, html: string): Promise<unknown>;
  /** An issue's comments, oldest first: what a pull reads its claim back from (PRONTO-341). */
  comments(project: string, id: string): Promise<Comment[]>;
  links(project: string, id: string): Promise<{ url: string }[]>;
  link(project: string, id: string, url: string, title: string): Promise<unknown>;
}

/** HTML-escaped text, for a comment. */
export const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
