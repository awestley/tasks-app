// Tasks. One app that fits wherever it is shown: full screen or a browser tab, a column in
// Personal Command, or the small companion box beside the workspace (westley-app docs/companion.md).
//
// Wide: sidebar (views, projects, labels), the list, and the open task beside it.
// Narrow: the sidebar becomes a drawer and the task opens over the list.
// Phone: a native layout (phone.tsx): bottom tabs, a + button, a quick add sheet on the keyboard,
// swipe actions, and the task full screen.
// Companion: quick add at the top, a view picker, and a compact list.
import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import {
  ArrowDownWideNarrow,
  Bell,
  BellOff,
  CalendarDays,
  CheckCheck,
  CircleAlert,
  CloudOff,
  ExternalLink,
  ListFilter,
  LoaderCircle,
  MoreHorizontal,
  Pencil,
  Plus,
  RefreshCw,
  RotateCcw,
  Trash2,
  Hourglass,
} from "lucide-react";

import {
  useCommands,
  useHosted,
  usePaneTitle,
  usePc,
  useSurface,
} from "@awestley/pc-runtime/react";
import {
  api,
  headingsOf,
  kindOf,
  localDate,
  spaceNames,
  spaceOf,
  type Project,
  type Space,
  type Task,
} from "./api";
import { ContextMenu, type MenuEntry, type MenuRequest } from "./ContextMenu";
import { DeepThink } from "./DeepThink";
import {
  openConversations,
  openFor,
  readThinkParam,
  setOpenConversations,
  subscribeOpen,
  type OpenConversation,
  type ThinkTarget,
} from "./deepThinkApi";
import { GoalHeader } from "./GoalHeader";
import { completionLine, isActiveGoal, isWaiting } from "./goals";
import { AddHeading, HeadingRow } from "./HeadingRow";
import { clearStaleNotifications, disableBrowserPush } from "./PushSettings";
import { MainColumn, PhonePage } from "./layouts";
import { BellPanel, Linked, ToastView, type Toast } from "./pieces";
import { QuickAdd, type NewTask, type QuickDefaults } from "./QuickAdd";
import {
  hashFor,
  read,
  readRoute,
  store,
  viewNames,
  type View,
} from "./routes";
import { handleShortcut } from "./shortcuts";
import { Sidebar } from "./Sidebar";
import { NativeSignIn, SignIn } from "./SignIn";
import { native, nativeSignedOut } from "./native";
import {
  applyUpdate,
  dismissUpdate,
  subscribeUpdate,
  updateNotice,
} from "./appUpdate";
import {
  dateOptions,
  moveMenu,
  priorityMenu,
  rowMenu,
  taskCount,
  taskMenu,
} from "./taskMenus";
import { SelectionBar } from "./SelectionBar";
import { TaskRow } from "./TaskRow";
import { usePressMenu } from "./usePressMenu";
import { useTaskGroups } from "./useTaskGroups";
import { VoiceCapture, type VoiceFields } from "./VoiceCapture";
import { voiceAvailable } from "./voice";
import type { W } from "./workspaceContext";
import { TaskDetail } from "./TaskDetail";
import {
  Modal,
  ProjectEditor,
  SettingsPanel,
  ShortcutsDialog,
} from "./dialogs";
import { autoReminder, scheduleReminders, usePermission } from "./reminders";
import { inAllTasks, listIdsOf, superseded } from "./headings";
import * as S from "./store";
import {
  holdKeyboard,
  swipeRow,
  TabBar,
  useKeyboardInset,
  useMedia,
  type PhoneTab,
} from "./phone";
import {
  DatePicker,
  type Due,
  dueLabel,
  formatTime,
  priorityNames,
  recurrenceLabel,
} from "./ui";

const COMPACT_BELOW = 480;

/** The values an undo puts back. A move also clears the heading, so undoing it restores that too. */
function undoValues(task: Task, changes: S.TaskChanges): S.TaskChanges {
  const before = Object.fromEntries(
    Object.keys(changes).map((k) => [k, task[k as keyof Task]]),
  ) as S.TaskChanges;
  if ("project_id" in changes || "space" in changes)
    before.heading_id = task.heading_id ?? null;
  return before;
}

export function App({ companion = false }: { companion?: boolean }) {
  const pc = usePc();
  const hosted = useHosted();
  const surface = useSurface();
  const phase = S.useStore((s) => s.phase);
  useEffect(() => {
    S.boot();
    S.startLive();
    // The service worker completed a task from a reminder.
    navigator.serviceWorker?.addEventListener("message", (e) => {
      if (e.data?.type === "tasks-changed") S.refreshSoon(0);
    });
    if ("serviceWorker" in navigator && location.protocol !== "file:")
      navigator.serviceWorker.register("./sw.js").catch(() => {});
  }, []);
  // On a Smithy rail or in a small float (smithy-app docs/desk.md), the full app shows its compact
  // layout, the same one companion.html uses, and goes back to full size when it has room again.
  const compact =
    companion ||
    ((surface.kind === "docked" || surface.kind === "floating") &&
      surface.width > 0 &&
      surface.width < COMPACT_BELOW);
  useEffect(() => {
    document.documentElement.classList.toggle("is-companion", compact);
  }, [compact]);
  if (phase === "loading")
    return (
      <div className="loading">
        <LoaderCircle className="spin" />
      </div>
    );
  if (phase === "signed-out")
    return native ? <NativeSignIn /> : <SignIn hosted={hosted} />;
  return (
    <Workspace
      companion={compact}
      hosted={hosted}
      width={surface.width}
      surfaceKind={surface.kind}
      detent={surface.detent}
      pc={pc}
    />
  );
}

function Workspace({
  companion,
  hosted,
  width,
  surfaceKind,
  detent,
  pc,
}: {
  companion: boolean;
  hosted: boolean;
  width: number;
  surfaceKind: string;
  detent?: string;
  pc: ReturnType<typeof usePc>;
}) {
  const user = S.useStore((s) => s.user)!;
  const config = S.useStore((s) => s.config);
  const allTasks = S.useStore((s) => s.tasks);
  const allProjects = S.useStore((s) => s.projects);
  // Work and personal are never shown together: everything below sees only the current space.
  const space = S.useStore((s) => s.space);
  const tasks = useMemo(
    () => allTasks.filter((t) => spaceOf(t) === space),
    [allTasks, space],
  );
  const projects = useMemo(
    () => allProjects.filter((p) => spaceOf(p) === space),
    [allProjects, space],
  );
  const online = S.useStore((s) => s.online);
  const pending = S.useStore((s) => s.pending);
  const retrying = S.useStore((s) => s.retrying);
  const expired = S.useStore((s) => s.expired);
  const problem = S.useStore((s) => s.problem);
  const permission = usePermission();

  const initial = readRoute();
  const [view, setView] = useState<View>(
    () =>
      initial.view ||
      (companion ? (read("tasks.companionView") as View) || "today" : "today"),
  );
  const [openId, setOpenId] = useState<string | null>(initial.taskId);
  const [search, setSearch] = useState("");
  const [sort, setSort] = useState(read("tasks.sort") || "smart");
  const [priorityFilter, setPriorityFilter] = useState(false);
  const [sidebarPref, setSidebarPref] = useState(
    read("tasks.sidebar") !== "hidden",
  );
  const [drawer, setDrawer] = useState(false);
  const [quick, setQuick] = useState<QuickDefaults | null>(null);
  const [voice, setVoice] = useState(false);
  const voiceConfig = S.useStore((s) => s.voice);
  const canVoice = voiceAvailable(voiceConfig, {
    mediaDevices: !!navigator.mediaDevices?.getUserMedia,
    mediaRecorder: typeof MediaRecorder !== "undefined",
  });
  const [inlineAdd, setInlineAdd] = useState<string | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [menu, setMenu] = useState<MenuRequest | null>(null);
  const [picker, setPicker] = useState<{
    task: Task;
    anchor: DOMRect | { x: number; y: number };
    many?: Task[];
  } | null>(null);
  // Tasks picked to change together. Only tasks in the current list stay picked.
  const [picked, setPicked] = useState<string[]>([]);
  const pickAnchor = useRef<string | null>(null);
  const [bell, setBell] = useState<DOMRect | null>(null);
  const [settings, setSettings] = useState(false);
  const [shortcuts, setShortcuts] = useState(false);
  const [projectEditor, setProjectEditor] = useState<
    Project | "new" | "new-list" | null
  >(null);
  const [addingHeading, setAddingHeading] = useState(false);
  const [renamingHeading, setRenamingHeading] = useState<string | null>(null);
  const [toast, setToast] = useState<Toast | null>(null);
  // The deep think conversation shown, if any. A notification can ask for one (?deepthink=).
  const [think, setThink] = useState<ThinkTarget | null>(() =>
    readThinkParam(location.search),
  );
  const thinking = useSyncExternalStore(subscribeOpen, openConversations);
  // A new deploy is ready and reloading now would interrupt (appUpdate.ts).
  const updateReady = useSyncExternalStore(subscribeUpdate, updateNotice);
  const [finishing, setFinishing] = useState<Set<string>>(new Set());
  const [focusKey, setFocusKey] = useState(0);
  const searchRef = useRef<HTMLInputElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const hovered = useRef<string | null>(null);
  const { press, pointerType, menuFor } = usePressMenu(setMenu);
  const gPending = useRef(0);
  const lastEscape = useRef(0);

  const today = localDate();
  const wide = !companion && width >= 900;
  const sidebarDocked = wide && sidebarPref;
  const narrow = !companion && width < 700;
  // Wider than a phone, a task opens in a large view over the list, with its details on the right.
  const detailModal = !companion && !narrow;
  // A phone, or a phone-sized browser window: the native layout. A narrow column on a desktop
  // keeps the drawer layout.
  const coarse = useMedia("(pointer: coarse)");
  const phone = narrow && (coarse || (!hosted && width < 560));
  const [phoneScreen, setPhoneScreen] = useState<"list" | "search" | "browse">(
    "list",
  );
  const [scrolled, setScrolled] = useState(false);
  useKeyboardInset(phone);
  useEffect(() => {
    if (!phone) return;
    const update = () => setScrolled(scrollY > 36);
    addEventListener("scroll", update, { passive: true });
    update();
    return () => removeEventListener("scroll", update);
  }, [phone, phoneScreen, view]);
  const floating = surfaceKind === "floating";
  const peek = surfaceKind === "sheet" && detent === "peek";

  /* ---------- notices ---------- */

  const notify = useCallback(
    (text: string, undo?: () => void) =>
      setToast({ id: Date.now(), text, undo }),
    [],
  );
  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), toast.undo ? 7000 : 3500);
    return () => clearTimeout(t);
  }, [toast]);
  useEffect(() => {
    if (problem) {
      setToast({ id: Date.now(), text: problem, error: true });
      S.clearProblem();
    }
  }, [problem]);

  /* ---------- reminders on this device ---------- */

  useEffect(
    () =>
      scheduleReminders(tasks, (task) => {
        const text = `Reminder: ${task.title}${task.due_time ? " · " + formatTime(task.due_time) : ""}`;
        if (hosted) pc.notify(text, "info");
        else notify(text);
      }),
    [tasks, hosted, pc, notify],
  );
  // Pushed notifications for tasks finished elsewhere go away, and the app badge follows the list.
  useEffect(() => clearStaleNotifications(tasks), [tasks]);

  /* ---------- routes ---------- */

  // The address this page last set itself, so a link opened from outside (a notification, Siri in the
  // iPhone and Mac apps) can be told apart and leave the phone's Search or Browse screen for the list.
  const ownHash = useRef("");
  useEffect(() => {
    const follow = () => {
      const route = readRoute();
      if (route.view) setView(route.view);
      if (route.view && location.hash !== ownHash.current) {
        setPhoneScreen("list");
        setSearch("");
      }
      setOpenId(route.taskId);
    };
    window.addEventListener("hashchange", follow);
    return () => window.removeEventListener("hashchange", follow);
  }, []);
  // A link to a task or project in the other space opens that space.
  useEffect(() => {
    const t = openId && allTasks.find((x) => x.id === openId);
    const p =
      view.startsWith("project:") &&
      allProjects.find((x) => x.id === view.slice(8));
    const target = t || p;
    if (target && spaceOf(target) !== S.getState().space)
      S.setSpace(spaceOf(target));
    // Only when the route changes, so another tab switching space is not undone here.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [view, openId, allTasks.length > 0]);
  // Another view switched space: leave a project of the other space.
  useEffect(() => {
    if (
      view.startsWith("project:") &&
      allProjects.some((p) => p.id === view.slice(8) && spaceOf(p) !== space)
    )
      navigate("today");
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [space]);
  function switchSpace(next: Space) {
    if (next === space) return;
    S.setSpace(next);
    const screen = phoneScreen;
    navigate(
      view.startsWith("project:") || view.startsWith("label:") ? "today" : view,
    );
    // Switching from the phone's Browse screen stays there.
    if (screen === "browse") setPhoneScreen("browse");
  }
  // #/task/<id> on its own: show the task's list behind it.
  useEffect(() => {
    if (initial.view || !initial.taskId) return;
    const t = allTasks.find((x) => x.id === initial.taskId);
    if (t)
      setView(
        t.completed
          ? "completed"
          : t.project_id
            ? `project:${t.project_id}`
            : "inbox",
      );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tasks.length > 0]);
  useEffect(() => {
    const target = hashFor(view, openId);
    if (location.hash !== target) history.replaceState(null, "", target + "");
    if (new URLSearchParams(location.search).has("task"))
      history.replaceState(null, "", location.pathname + target);
    if (companion) store("tasks.companionView", view);
  }, [view, openId, companion]);

  function navigate(next: View) {
    setSearch("");
    setDrawer(false);
    setPhoneScreen("list");
    setOpenId(null);
    setSelected(null);
    setInlineAdd(null);
    setAddingHeading(false);
    setRenamingHeading(null);
    clearPicks();
    if (next !== view) {
      setView(next);
      if (!companion) location.hash = ownHash.current = hashFor(next);
    }
  }

  /* ---------- derived lists ---------- */

  const active = useMemo(() => tasks.filter((t) => !t.completed), [tasks]);
  const listIds = useMemo(() => listIdsOf(projects), [projects]);
  const labels = useMemo(
    () => Array.from(new Set(tasks.flatMap((t) => t.labels))).sort(),
    [tasks],
  );
  const selectedProject = view.startsWith("project:")
    ? projects.find((p) => p.id === view.slice(8))
    : null;
  const title = search
    ? "Search"
    : selectedProject?.name ||
      viewNames[view] ||
      (view.startsWith("label:") ? "@" + view.slice(6) : "Tasks");
  const openTask = openId ? tasks.find((t) => t.id === openId) || null : null;
  // A link can name a project before the list has loaded, so only leave one that was really there.
  const projectSeen = useRef(false);
  useEffect(() => {
    if (!view.startsWith("project:")) projectSeen.current = false;
    else if (selectedProject) projectSeen.current = true;
    else if (projectSeen.current) {
      projectSeen.current = false;
      setView("inbox");
    }
  }, [view, selectedProject]);
  usePaneTitle(
    openTask && !detailModal ? openTask.title : companion ? null : title,
  );

  const {
    shown,
    overdue,
    groups,
    flat,
    waiting: waitingCount,
  } = useTaskGroups({
    tasks,
    view,
    search,
    sort,
    priorityFilter,
    today,
    finishing,
    selectedProject,
    projects,
  });
  const pickedSet = useMemo(() => new Set(picked), [picked]);
  const chosen = flat.filter((t) => pickedSet.has(t.id));
  const picking = chosen.length > 0;
  useEffect(() => {
    // Drop tasks that left the list: completed, deleted, moved or filtered out.
    const visible = new Set(flat.map((t) => t.id));
    setPicked((ids) =>
      ids.every((id) => visible.has(id))
        ? ids
        : ids.filter((id) => visible.has(id)),
    );
  }, [flat]);
  function clearPicks() {
    setPicked([]);
    pickAnchor.current = null;
  }
  const pickAll = () => setPicked(flat.map((t) => t.id));
  const pickTask = (task: Task) => {
    setPicked((ids) => (ids.includes(task.id) ? ids : [...ids, task.id]));
    pickAnchor.current = task.id;
  };
  const clickRow = (task: Task, e: React.MouseEvent) => {
    if ((e.target as Element).closest(".row-menu, .row-actions, .task-project"))
      return false;
    if (e.shiftKey && (picking || pickAnchor.current)) {
      const ids = flat.map((t) => t.id);
      const from = ids.indexOf(pickAnchor.current ?? task.id),
        to = ids.indexOf(task.id);
      const range =
        from === -1
          ? [task.id]
          : ids.slice(Math.min(from, to), Math.max(from, to) + 1);
      setPicked((current) => Array.from(new Set([...current, ...range])));
      if (from === -1) pickAnchor.current = task.id;
      return true;
    }
    if (!(e.metaKey || e.ctrlKey || e.shiftKey || picking)) return false;
    setPicked((current) =>
      current.includes(task.id)
        ? current.filter((id) => id !== task.id)
        : [...current, task.id],
    );
    pickAnchor.current = task.id;
    return true;
  };

  /* ---------- actions ---------- */

  const thinkTask = (t: ThinkTarget) =>
    t.task_id ? allTasks.find((x) => x.id === t.task_id) : undefined;
  const thinkName = (t: ThinkTarget) =>
    t.kind === "checkin"
      ? "Daily check-in"
      : t.task_id
        ? (thinkTask(t)?.title ?? "")
        : (allProjects.find((p) => p.id === t.project_id)?.name ?? "");
  const thinkSpace = (t: ThinkTarget): Space | null => {
    if (t.kind === "checkin") return null;
    const item = thinkTask(t) ?? allProjects.find((p) => p.id === t.project_id);
    return item ? spaceOf(item) : null;
  };
  const projectName = (id: string | null) =>
    projects.find((p) => p.id === id)?.name || "Inbox";
  function addTask(fields: NewTask) {
    const task = S.createTask(fields);
    const where = [
      projectName(task.project_id),
      task.due_date && dueLabel(task.due_date, task.due_time),
    ]
      .filter(Boolean)
      .join(" · ");
    notify(`Added to ${where}`, () => S.deleteTask(task.id));
    if (
      task.due_time &&
      task.reminder_minutes !== null &&
      permission === "default" &&
      !read("tasks.askedNotify")
    ) {
      store("tasks.askedNotify", "1");
      setTimeout(() => setBell(bellAnchor()), 400);
    }
    return task;
  }
  function addVoiceTasks(list: VoiceFields[]) {
    const created = list.map((fields) => S.createTask(fields));
    notify(
      created.length === 1
        ? `Added to ${allProjects.find((p) => p.id === created[0].project_id)?.name || "Inbox"}`
        : `${created.length} tasks added`,
      () => created.forEach((t) => S.deleteTask(t.id)),
    );
  }
  /** Leave quick add for the voice dialog, which starts recording at once. */
  const openVoice = canVoice
    ? () => {
        setQuick(null);
        setInlineAdd(null);
        setVoice(true);
      }
    : undefined;
  function toggle(task: Task) {
    if (task.completed) {
      S.patchTask(task.id, { completed: false });
      notify("Task restored", () => S.patchTask(task.id, { completed: true }));
      return;
    }
    S.patchTask(task.id, { completed: true });
    setFinishing((s) => new Set(s).add(task.id));
    setTimeout(
      () =>
        setFinishing((s) => {
          const n = new Set(s);
          n.delete(task.id);
          return n;
        }),
      900,
    );
    if (openId === task.id && !detailModal) setOpenId(null);
    // In a goal, one factual line says what moved and what is next.
    const goal = projects.find(
      (p) => p.id === task.project_id && isActiveGoal(p),
    );
    notify(
      goal
        ? completionLine(goal, tasks, task)
        : task.recurrence
          ? `Completed. Next: ${recurrenceLabel[task.recurrence].toLowerCase()}`
          : "Task completed",
      () => S.patchTask(task.id, { completed: false, undo: true }),
    );
  }
  function patch(task: Task, changes: S.TaskChanges, message?: string) {
    const before = undoValues(task, changes);
    S.patchTask(task.id, changes);
    if (message) notify(message, () => S.patchTask(task.id, before));
  }
  const schedule = (task: Task, due: string | null) =>
    patch(
      task,
      due
        ? { due_date: due }
        : {
            due_date: null,
            due_time: null,
            reminder_minutes: null,
            recurrence: null,
          },
      due ? `Scheduled for ${dueLabel(due)}` : "Date removed",
    );
  const setPriority = (task: Task, p: number) =>
    patch(
      task,
      { priority: p },
      `Priority set to ${priorityNames[p].toLowerCase()}`,
    );
  const duplicate = (task: Task) => {
    const copy = S.createTask({
      title: task.title,
      description: task.description,
      project_id: task.project_id,
      heading_id: task.heading_id ?? null,
      space: spaceOf(task),
      due_date: task.due_date,
      due_time: task.due_time,
      time_zone: task.time_zone,
      reminder_minutes: task.reminder_minutes,
      priority: task.priority,
      labels: task.labels,
      recurrence: task.recurrence,
      checklist: task.checklist.map(({ title, completed }) => ({
        id: crypto.randomUUID(),
        title,
        completed,
      })),
    });
    notify("Task duplicated", () => S.deleteTask(copy.id));
  };
  const recreate = (task: Task) =>
    S.createTask({
      id: task.id,
      title: task.title,
      description: task.description,
      project_id: task.project_id,
      heading_id: task.heading_id ?? null,
      space: spaceOf(task),
      due_date: task.due_date,
      due_time: task.due_time,
      time_zone: task.time_zone,
      reminder_minutes: task.reminder_minutes,
      priority: task.priority,
      labels: task.labels,
      recurrence: task.recurrence,
      checklist: task.checklist,
      completed: task.completed,
      completed_at: task.completed_at,
      cue: task.cue ?? null,
      effort_minutes: task.effort_minutes ?? null,
    });
  const removeTask = (task: Task) => {
    S.deleteTask(task.id);
    if (openId === task.id) setOpenId(null);
    notify("Task deleted", () => recreate(task));
  };
  const copy = (text: string, message: string) =>
    navigator.clipboard.writeText(text).then(
      () => notify(message),
      () =>
        setToast({
          id: Date.now(),
          text: "Copying is not available in this browser.",
          error: true,
        }),
    );
  const goToProject = (task: Task) =>
    navigate(task.project_id ? `project:${task.project_id}` : "inbox");
  /** Opens the conversation for a project, a task, a stuck task or the day, resuming an open one. */
  const deepThink = (next: ThinkTarget) => {
    setMenu(null);
    setThink(next);
  };
  /** "Resume deep think" when an open conversation has the same target. */
  const thinkLabel = (next: ThinkTarget) =>
    openFor(thinking, next) ? "Resume deep think" : "Deep think";
  // Which conversations are open, for the Resume labels. A server without them has none.
  useEffect(() => {
    api<OpenConversation[]>("/conversations?open=true").then(
      setOpenConversations,
      () => {},
    );
  }, []);
  useEffect(() => {
    const params = new URLSearchParams(location.search);
    if (!params.has("deepthink")) return;
    params.delete("deepthink");
    params.delete("project");
    const query = params.toString();
    history.replaceState(
      null,
      "",
      location.pathname + (query ? "?" + query : "") + location.hash,
    );
  }, []);
  const rescheduleOverdue = () => {
    const moved = overdue.map((t) => ({ id: t.id, due: t.due_date }));
    for (const t of overdue) S.patchTask(t.id, { due_date: today });
    notify(`${moved.length} moved to today`, () =>
      moved.forEach((m) => S.patchTask(m.id, { due_date: m.due })),
    );
  };
  /** Changes several tasks at once; one undo puts every task back. */
  function patchMany(
    list: Task[],
    changes: (task: Task) => S.TaskChanges,
    message: string,
  ) {
    const steps = list.map((task) => {
      const after = changes(task);
      const before = undoValues(task, after);
      return { id: task.id, before, after };
    });
    for (const step of steps) S.patchTask(step.id, step.after);
    notify(message, () =>
      steps.forEach((step) => S.patchTask(step.id, step.before)),
    );
  }
  const bulk = {
    complete: () => {
      const restore = chosen.every((t) => t.completed);
      const list = chosen.filter((t) => t.completed === restore);
      for (const t of list) S.patchTask(t.id, { completed: !restore });
      if (!restore) {
        setFinishing((s) => new Set([...s, ...list.map((t) => t.id)]));
        setTimeout(
          () =>
            setFinishing((s) => {
              const n = new Set(s);
              for (const t of list) n.delete(t.id);
              return n;
            }),
          900,
        );
      }
      notify(
        `${taskCount(list.length)} ${restore ? "restored" : "completed"}`,
        () =>
          list.forEach((t) =>
            S.patchTask(
              t.id,
              restore ? { completed: true } : { completed: false, undo: true },
            ),
          ),
      );
    },
    schedule: (due: string | null) =>
      patchMany(
        chosen,
        () =>
          due
            ? { due_date: due }
            : {
                due_date: null,
                due_time: null,
                reminder_minutes: null,
                recurrence: null,
              },
        due
          ? `${taskCount(chosen.length)} scheduled for ${dueLabel(due)}`
          : `Date removed from ${taskCount(chosen.length)}`,
      ),
    pickDate: (anchor: DOMRect | { x: number; y: number }) =>
      chosen[0] && setPicker({ task: chosen[0], anchor, many: chosen }),
    priority: (priority: number) =>
      patchMany(
        chosen,
        () => ({ priority }),
        `Priority set to ${priorityNames[priority].toLowerCase()}`,
      ),
    move: (project_id: string | null, name: string) =>
      patchMany(
        chosen,
        () => ({ project_id }),
        `${taskCount(chosen.length)} moved to ${name}`,
      ),
    space: (space: Space) =>
      patchMany(
        chosen,
        () => ({ space, project_id: null }),
        `${taskCount(chosen.length)} moved to ${spaceNames[space]}`,
      ),
    remove: () => {
      const list = chosen;
      for (const t of list) S.deleteTask(t.id);
      if (openId && list.some((t) => t.id === openId)) setOpenId(null);
      notify(`${taskCount(list.length)} deleted`, () => list.forEach(recreate));
    },
  };
  const openDetail = (task: Task) => {
    setSelected(task.id);
    setOpenId(task.id);
  };
  const openInColumn = (task: Task) =>
    pc.open(`pc://tasks/task/${task.id}`, { placement: "new-column" });
  const openFull = () =>
    pc.open(location.pathname.replace(/companion\.html$/, "") + hashFor(view), {
      placement: "new-column",
    });
  const openQuick = (defaults?: QuickDefaults) => {
    if (companion) {
      setFocusKey(Date.now());
      return;
    }
    holdKeyboard();
    setQuick(
      defaults || {
        project_id: selectedProject?.id ?? null,
        due_date: view === "today" ? today : null,
        labels: view.startsWith("label:") ? [view.slice(6)] : [],
      },
    );
  };
  const newProject = (name: string) => {
    const colors = [
      "#db4035",
      "#ff9933",
      "#7ecc49",
      "#14aaf5",
      "#884dff",
      "#e05194",
      "#299438",
    ];
    return S.createProject(
      name.slice(0, 100),
      colors[projects.length % colors.length],
    );
  };
  const bellAnchor = () =>
    (
      document.querySelector(".bell-button") as HTMLElement | null
    )?.getBoundingClientRect() || new DOMRect(innerWidth - 40, 40, 0, 0);

  /* ---------- menus ---------- */

  const sheet = () => phone || pointerType.current === "touch";
  const addTaskIn = (next: View): MenuEntry[] => [
    {
      label: "Add task",
      icon: <Plus size={16} />,
      action: () => {
        navigate(next);
        setTimeout(() =>
          openQuick({
            project_id: next.startsWith("project:") ? next.slice(8) : null,
            due_date: next === "today" ? today : null,
          }),
        );
      },
    },
  ];
  /** Reopen every checked item in a list; one undo checks them again. */
  const checkedIn = (project: Project) =>
    tasks.filter(
      (t) => t.project_id === project.id && t.completed && !superseded(t),
    );
  const uncheckAll = (project: Project) => {
    const done = checkedIn(project);
    for (const t of done) S.patchTask(t.id, { completed: false });
    notify(
      `${done.length} ${done.length === 1 ? "item" : "items"} unchecked`,
      () => done.forEach((t) => S.patchTask(t.id, { completed: true })),
    );
  };
  const uncheckEntry = (project: Project | null | undefined): MenuEntry[] =>
    project && kindOf(project) === "list" && checkedIn(project).length
      ? [
          {
            label: "Uncheck all",
            icon: <RotateCcw size={16} />,
            action: () => uncheckAll(project),
          },
        ]
      : [];
  const projectMenu = (project: Project): MenuEntry[] => {
    const list = kindOf(project) === "list";
    return [
      ...addTaskIn(`project:${project.id}`),
      ...uncheckEntry(project),
      {
        label: list ? "Edit list" : "Edit project",
        icon: <Pencil size={16} />,
        action: () => setProjectEditor(project),
      },
      "separator",
      {
        label: list ? "Delete list" : "Delete project",
        icon: <Trash2 size={16} />,
        danger: true,
        confirm: "Confirm delete",
        action: () => {
          S.deleteProject(project.id);
          if (view === `project:${project.id}`) navigate("inbox");
          notify(
            list
              ? "List deleted. Its items moved to Inbox."
              : "Project deleted. Its tasks moved to Inbox.",
          );
        },
      },
    ];
  };
  const headingMenu = (headingId: string): MenuEntry[] => [
    {
      label: "Rename",
      icon: <Pencil size={16} />,
      action: () => setRenamingHeading(headingId),
    },
    "separator",
    {
      label: "Delete heading",
      icon: <Trash2 size={16} />,
      danger: true,
      confirm: "Confirm delete",
      action: () => {
        S.deleteHeading(headingId);
        notify("Heading deleted");
      },
    },
  ];
  const listMenu = (): MenuEntry[] => [
    {
      label: "Add task",
      icon: <Plus size={16} />,
      shortcut: "Q",
      key: "q",
      action: () => openQuick(),
    },
    "separator",
    {
      label: "Sort by",
      icon: <ArrowDownWideNarrow size={16} />,
      items: [
        ["smart", "Due date"],
        ["priority", "Priority"],
        ["name", "Name"],
      ].map(([value, label]) => ({
        label,
        checked: sort === value,
        action: () => {
          setSort(value);
          store("tasks.sort", value);
        },
      })),
    },
    {
      label: "High priority only",
      icon: <ListFilter size={16} />,
      checked: priorityFilter,
      action: () => setPriorityFilter(!priorityFilter),
    },
    ...(overdue.length
      ? [
          {
            label: "Move overdue to today",
            icon: <CalendarDays size={16} />,
            action: rescheduleOverdue,
          },
        ]
      : []),
    ...(selectedProject
      ? [
          {
            label: "Add heading",
            icon: <Plus size={16} />,
            action: () => setAddingHeading(true),
          },
        ]
      : []),
    ...uncheckEntry(selectedProject),
    "separator",
    {
      label: "Refresh",
      icon: <RefreshCw size={16} />,
      action: () => S.refresh(),
    },
  ];
  const openMenuAt = (
    e: React.MouseEvent,
    entries: MenuEntry[],
    title?: string,
    target?: string,
  ) => {
    const box = (e.currentTarget as HTMLElement).getBoundingClientRect();
    setMenu({
      x: box.right,
      y: box.bottom + 4,
      entries,
      title,
      target,
      sheet: sheet(),
    });
  };

  /* ---------- page behaviour ---------- */

  useCommands(
    [
      { id: "new-task", label: "New task", shortcut: "Mod+Shift+T" },
      { id: "search-tasks", label: "Search tasks" },
      { id: "reminders", label: "Task reminders" },
      { id: "settings", label: "Tasks settings" },
    ],
    (id) => {
      if (id === "new-task") openQuick();
      if (id === "search-tasks") {
        if (companion) openFull();
        else searchRef.current?.focus();
      }
      if (id === "reminders") setBell(bellAnchor());
      if (id === "settings") setSettings(true);
    },
  );

  const target = () =>
    flat.find((t) => t.id === (selected || hovered.current)) || null;
  const modalOpen = !!(
    think ||
    quick ||
    voice ||
    settings ||
    shortcuts ||
    projectEditor ||
    menu ||
    picker ||
    bell
  );
  const keyRef = useRef<(e: KeyboardEvent) => void>(() => {});
  useEffect(() => {
    const handler = (e: KeyboardEvent) => keyRef.current(e);
    window.addEventListener("keydown", handler);
    return () => window.removeEventListener("keydown", handler);
  }, []);

  /* ---------- pieces ---------- */

  // On a phone a row also swipes: right completes, left schedules.
  const rowHandlers = (task: Task) => {
    const { entries, title } = rowMenu(task, w);
    const menuProps = menuFor(entries, title, task.id);
    // While picking, a tap picks the row instead of swiping it.
    if (!phone || picking) return menuProps;
    const swipe = swipeRow({
      right: () => toggle(task),
      left: () =>
        setMenu({
          x: innerWidth / 2,
          y: innerHeight / 2,
          entries: dateOptions(task, w),
          title: "Schedule",
          target: task.id,
          sheet: true,
        }),
      began: () => clearTimeout(press.current.timer),
    });
    return {
      ...menuProps,
      ...swipe,
      onPointerDown: (e: React.PointerEvent<HTMLElement>) => {
        menuProps.onPointerDown(e);
        swipe.onPointerDown(e);
      },
      onPointerMove: (e: React.PointerEvent<HTMLElement>) => {
        menuProps.onPointerMove(e);
        swipe.onPointerMove(e);
      },
    };
  };

  const counts = {
    today: active.filter(
      (t) => t.due_date && t.due_date <= today && !isWaiting(t),
    ).length,
    inbox: active.filter((t) => !t.project_id).length,
    upcoming: active.filter((t) => t.due_date && t.due_date > today).length,
    all: active.filter((t) => inAllTasks(t, listIds)).length,
    completed: tasks.length - active.length,
  };

  const w: W = {
    companion,
    hosted,
    phone,
    wide,
    narrow,
    detailModal,
    sidebarDocked,
    coarse,
    pc,
    user,
    space,
    switchSpace,
    projects,
    active,
    labels,
    counts,
    permission,
    view,
    search,
    setSearch,
    today,
    title,
    selectedProject,
    sort,
    setSort,
    priorityFilter,
    setPriorityFilter,
    shown,
    flat,
    groups,
    openId,
    setOpenId,
    selected,
    setSelected,
    picked: pickedSet,
    chosen,
    picking,
    pickTask,
    pickAll,
    clearPicks,
    clickRow,
    bulk,
    inlineAdd,
    setInlineAdd,
    drawer,
    setDrawer,
    sidebarPref,
    setSidebarPref,
    phoneScreen,
    setPhoneScreen,
    menu,
    setMenu,
    setPicker,
    finishing,
    hovered,
    searchRef,
    listRef,
    lastEscape,
    gPending,
    toast,
    setToast,
    modalOpen,
    target,
    navigate,
    openQuick,
    openDetail,
    openInColumn,
    toggle,
    schedule,
    setPriority,
    patch,
    duplicate,
    copy,
    removeTask,
    goToProject,
    deepThink,
    thinkLabel,
    menuFor,
    openMenuAt,
    rowHandlers,
    addTaskIn,
    projectMenu,
    listMenu,
    setProjectEditor,
    setSettings,
    setShortcuts,
    setBell,
    setFocusKey,
  };
  keyRef.current = (e: KeyboardEvent) => handleShortcut(e, w);

  const sections = (
    <>
      {picking && (phone || companion) && <SelectionBar w={w} />}
      {selectedProject && !search && (
        <GoalHeader project={selectedProject} tasks={tasks} />
      )}
      <div className="task-groups" ref={listRef} role="list">
        {groups.map((g) => {
          if (
            !g.tasks.length &&
            !g.heading &&
            g.key !== "main" &&
            g.key !== "search" &&
            g.key !== "add"
          )
            return null;
          return (
            <section
              className={`task-section ${g.overdue ? "is-overdue" : ""}`}
              key={g.key}
              data-group={g.key}
            >
              {g.heading ? (
                <HeadingRow
                  heading={g.heading}
                  color={selectedProject?.color || "var(--text-accent)"}
                  renaming={renamingHeading === g.heading.id}
                  rename={(name) => S.patchHeading(g.heading!.id, { name })}
                  stopRenaming={() => setRenamingHeading(null)}
                  openMenu={(e) =>
                    openMenuAt(e, headingMenu(g.heading!.id), g.heading!.name)
                  }
                />
              ) : (
                g.title && (
                  <h3 className={g.overdue ? "overdue" : ""}>
                    <span className="group-title">{g.title}</span>
                    {g.overdue && (
                      <button
                        onClick={rescheduleOverdue}
                        title="Move all to today"
                      >
                        Reschedule
                      </button>
                    )}
                  </h3>
                )
              )}
              {g.tasks.map((t) => (
                <TaskRow key={t.id} task={t} inGroup={g.key} w={w} />
              ))}
              {g.add &&
                view !== "completed" &&
                !search &&
                (!phone || view === "upcoming" || !!g.heading) &&
                (inlineAdd === g.key ? (
                  <QuickAdd
                    variant="inline"
                    projects={projects}
                    labels={labels}
                    defaults={g.add}
                    add={addTask}
                    createProject={newProject}
                    close={() => setInlineAdd(null)}
                    voice={openVoice}
                    autoFocus
                  />
                ) : (
                  !companion && (
                    <button
                      className="add-task-row"
                      onClick={() =>
                        phone ? openQuick(g.add) : setInlineAdd(g.key)
                      }
                    >
                      <span className="add-task-plus">
                        <Plus size={14} strokeWidth={2.5} />
                      </span>
                      Add task
                    </button>
                  )
                ))}
            </section>
          );
        })}
        {selectedProject && !search && !companion && (
          <AddHeading
            adding={addingHeading}
            setAdding={setAddingHeading}
            add={(name) => S.createHeading(selectedProject.id, name)}
          />
        )}
        {view === "today" && waitingCount > 0 && (
          <button
            className="waiting-line"
            onClick={() =>
              navigate(
                `label:${labels.find((l) => l.toLowerCase() === "waiting") ?? "waiting"}`,
              )
            }
          >
            <Hourglass size={14} />
            {waitingCount} waiting
          </button>
        )}
        {!flat.length && !headingsOf(selectedProject).length && (
          <div className="empty-state">
            <div>
              <CheckCheck size={30} />
            </div>
            <h2>
              {search
                ? "Nothing found"
                : view === "completed"
                  ? "No completed tasks"
                  : view === "today"
                    ? "All clear for today"
                    : "No tasks"}
            </h2>
            <p>
              {search
                ? "Try a different search."
                : view === "completed"
                  ? "Completed tasks show up here."
                  : companion
                    ? "Type above to add one."
                    : phone
                      ? "Tap + to add one."
                      : "Press Q to add one."}
            </p>
          </div>
        )}
      </div>
    </>
  );

  // The apps turn reminders on natively, in Settings, so the browser bell
  // would only show a permission the web view can never get.
  const bellButton = native ? null : (
    <button
      className={`icon-button bell-button ${permission === "granted" ? "is-on" : ""}`}
      aria-label="Reminders"
      title={
        permission === "granted" ? "Reminders are on" : "Turn on reminders"
      }
      onClick={(e) =>
        setBell((e.currentTarget as HTMLElement).getBoundingClientRect())
      }
    >
      {permission === "granted" ? <Bell size={17} /> : <BellOff size={17} />}
      {permission === "default" && <span className="dot" />}
    </button>
  );

  const waiting = `${pending} change${pending === 1 ? "" : "s"} will sync`;
  const saving = online && !retrying;
  const status =
    !online || pending ? (
      <div
        className={`sync-status ${saving ? "" : "is-offline"}`}
        role="status"
      >
        {saving ? (
          <RefreshCw size={12} className="spin" />
        ) : (
          <CloudOff size={12} />
        )}
        {saving
          ? "Saving…"
          : !online
            ? pending
              ? `Offline · ${waiting}`
              : "Offline"
            : `Server problem · ${waiting}`}
      </div>
    ) : null;

  const expiredBanner = expired && (
    <div className="expired-banner" role="alert">
      <CircleAlert size={15} />
      <span>Signed out. Changes are kept here until you sign in.</span>
      <a
        target="_top"
        href={
          hosted || location.pathname.startsWith("/apps/")
            ? "/login?next=" +
              encodeURIComponent(location.pathname + location.hash)
            : "./"
        }
      >
        Sign in
      </a>
    </div>
  );

  const sidebar = !companion && (
    <Sidebar w={w} status={status} bell={bellButton} />
  );

  const detail = openTask && (
    <TaskDetail
      key={openTask.id}
      task={openTask}
      projects={projects}
      allLabels={labels}
      overlay={!detailModal}
      modal={detailModal}
      step={(by) => {
        const i = flat.findIndex((t) => t.id === openTask.id);
        const next = i < 0 ? null : flat[i + by];
        if (next) {
          setOpenId(next.id);
          setSelected(next.id);
        }
      }}
      position={(() => {
        const i = flat.findIndex((t) => t.id === openTask.id);
        return { first: i <= 0, last: i < 0 || i === flat.length - 1 };
      })()}
      toggle={() => toggle(openTask)}
      patch={(changes) => S.patchTask(openTask.id, changes)}
      remove={() => removeTask(openTask)}
      close={() => setOpenId(null)}
      openMenu={(e, entries, title) =>
        openMenuAt(
          e,
          entries || taskMenu(openTask, w),
          title || openTask.title,
          openTask.id,
        )
      }
      projectMenu={() => moveMenu(openTask, w)}
      priorityMenu={() => priorityMenu(openTask, w)}
      openInColumn={
        hosted && (companion || detailModal)
          ? () => openInColumn(openTask)
          : undefined
      }
      linked={<Linked text={openTask.description} />}
      think={companion ? undefined : deepThink}
    />
  );

  const viewOptions: [View, string, React.ReactNode][] = [
    ["today", "Today", null],
    ["inbox", "Inbox", null],
    ["upcoming", "Upcoming", null],
    ["all", "All tasks", null],
    ["completed", "Completed", null],
    ...projects.map((p): [View, string, React.ReactNode] => [
      `project:${p.id}`,
      "# " + p.name,
      null,
    ]),
    ...labels.map((l): [View, string, React.ReactNode] => [
      `label:${l}`,
      "@" + l,
      null,
    ]),
  ];

  const voiceDialog = voice && (
    <VoiceCapture
      projects={allProjects}
      space={space}
      close={() => setVoice(false)}
      add={addVoiceTasks}
      sheet={phone}
    />
  );
  // Menus, notices and dialogs, shared by the full and phone layouts.
  const overlays = (
    <>
      {menu && <ContextMenu request={menu} close={() => setMenu(null)} />}
      {toast ? (
        <ToastView
          toast={toast}
          close={() => setToast(null)}
          top={phone && !!quick}
        />
      ) : (
        updateReady && (
          <ToastView
            toast={{
              id: 0,
              text: "Update ready",
              action: { label: "Reload", run: applyUpdate },
            }}
            close={dismissUpdate}
            top={phone && !!quick}
          />
        )
      )}
      {picker && (
        <DatePicker
          anchor={picker.anchor}
          value={liveTask(picker.task)}
          close={() => setPicker(null)}
          change={(next) => patchDue(liveTask(picker.task), next)}
          {...pickerZone(picker)}
        />
      )}
      {bell && (
        <BellPanel
          anchor={bell}
          close={() => setBell(null)}
          tasks={tasks}
          hosted={hosted}
        />
      )}
      {quick && (
        <Modal
          close={() => setQuick(null)}
          label="Add task"
          className={`is-quick${phone ? " is-sheet" : ""}`}
        >
          <QuickAdd
            variant="modal"
            projects={projects}
            labels={labels}
            defaults={quick}
            add={addTask}
            createProject={newProject}
            close={() => setQuick(null)}
            sheet={phone}
            voice={openVoice}
            autoFocus
          />
        </Modal>
      )}
      {voiceDialog}
      {think && (
        <DeepThink
          key={`${think.kind}:${think.project_id ?? ""}:${think.task_id ?? ""}`}
          target={think}
          name={thinkName(think)}
          space={thinkSpace(think)}
          full={phone || width < 900}
          close={() => setThink(null)}
          notify={(text) => notify(text)}
          openProject={(id) => {
            setThink(null);
            const p = allProjects.find((x) => x.id === id);
            if (p && spaceOf(p) !== space) S.setSpace(spaceOf(p));
            navigate(`project:${id}`);
          }}
        />
      )}
      {projectEditor && (
        <ProjectEditor
          project={typeof projectEditor === "string" ? null : projectEditor}
          kind={projectEditor === "new-list" ? "list" : "project"}
          close={() => setProjectEditor(null)}
          space={space}
          save={(name, color, projectSpace, kind, icon, goal) => {
            if (typeof projectEditor === "string") {
              const p = S.createProject(name, color, projectSpace, kind, icon);
              if (Object.keys(goal).length) S.patchProject(p.id, goal);
              if (projectSpace !== space) S.setSpace(projectSpace);
              navigate(`project:${p.id}`);
            } else {
              S.patchProject(projectEditor.id, {
                name,
                color,
                space: projectSpace,
                kind,
                icon,
                ...goal,
              });
              // The project and its tasks left this space.
              if (projectSpace !== spaceOf(projectEditor)) {
                navigate("today");
                notify(`Moved ${name} to ${spaceNames[projectSpace]}`);
              }
            }
            setProjectEditor(null);
          }}
          remove={
            typeof projectEditor === "string"
              ? undefined
              : () => {
                  S.deleteProject(projectEditor.id);
                  navigate("inbox");
                  setProjectEditor(null);
                }
          }
        />
      )}
      {settings && (
        <SettingsPanel
          user={user}
          shell={!!config.shell || hosted}
          unsent={pending}
          close={() => setSettings(false)}
          openShortcuts={() => {
            setSettings(false);
            setShortcuts(true);
          }}
          logout={() =>
            S.signOut(async () => {
              // In the apps, notifications are the app's own and it turns them off when it signs out.
              // A browser's push service that never answers (WebKit's can) must not hold up signing out.
              if (!native)
                await Promise.race([
                  disableBrowserPush().catch(() => {}),
                  new Promise((done) => setTimeout(done, 3000)),
                ]);
              await api("/auth/logout", "POST").catch((e) => {
                // Already ended on the server, so there is nothing left to revoke there.
                if (e.status !== 401) throw e;
              });
              nativeSignedOut();
            }).then(
              () => setSettings(false),
              (e) => setToast({ id: Date.now(), text: e.message, error: true }),
            )
          }
          deleteAccount={() =>
            S.signOut(async () => {
              await api("/me", "DELETE");
              nativeSignedOut();
            }).then(
              () => setSettings(false),
              (e) => setToast({ id: Date.now(), text: e.message, error: true }),
            )
          }
        />
      )}
      {shortcuts && <ShortcutsDialog close={() => setShortcuts(false)} />}
    </>
  );

  const parts = { sections, status, bellButton, expiredBanner, detail };

  /* ---------- companion ---------- */

  if (companion)
    return (
      <div
        className={`companion is-${surfaceKind}${peek ? " is-peek" : ""}${floating ? " is-floating" : ""}`}
      >
        {!peek && (
          <header className="companion-head">
            <select
              className="gl-dropdown"
              aria-label="List"
              value={view}
              onChange={(e) => navigate(e.target.value as View)}
            >
              {viewOptions.map(([id, label]) => (
                <option key={id} value={id}>
                  {label}
                </option>
              ))}
            </select>
            <span className="companion-count">
              {flat.filter((t) => !t.completed).length || ""}
            </span>
            <span className="spacer" />
            {status}
            {bellButton}
            {hosted && (
              <button
                className="icon-button"
                title="Open in a column"
                aria-label="Open in a column"
                onClick={openFull}
              >
                <ExternalLink size={15} />
              </button>
            )}
          </header>
        )}
        {expiredBanner}
        <QuickAdd
          variant="bar"
          projects={projects}
          labels={labels}
          defaults={{
            project_id: selectedProject?.id ?? null,
            due_date: view === "today" ? today : null,
            labels: view.startsWith("label:") ? [view.slice(6)] : [],
          }}
          add={addTask}
          createProject={newProject}
          focusKey={focusKey}
          voice={openVoice}
          placeholder={
            view === "today" ? "Add a task for today" : `Add to ${title}`
          }
        />
        {voiceDialog}
        {!peek && <div className="companion-list">{sections}</div>}
        {openTask && <div className="companion-detail">{detail}</div>}
        {toast && (
          <ToastView toast={toast} close={() => setToast(null)} compact />
        )}
        {menu && <ContextMenu request={menu} close={() => setMenu(null)} />}
        {picker && (
          <DatePicker
            anchor={picker.anchor}
            value={liveTask(picker.task)}
            close={() => setPicker(null)}
            change={(next) => patchDue(liveTask(picker.task), next)}
            {...pickerZone(picker)}
          />
        )}
        {bell && (
          <BellPanel
            anchor={bell}
            close={() => setBell(null)}
            tasks={tasks}
            hosted={hosted}
          />
        )}
        {shortcuts && <ShortcutsDialog close={() => setShortcuts(false)} />}
      </div>
    );

  function dueChanges(task: Task, next: Due): S.TaskChanges {
    return {
      due_date: next.due_date,
      due_time: next.due_date ? next.due_time : null,
      recurrence: next.due_date
        ? (next.recurrence as Task["recurrence"])
        : null,
      reminder_minutes:
        next.due_date && next.due_time
          ? task.due_time
            ? task.reminder_minutes
            : autoReminder()
          : null,
    };
  }
  /** The scheduler stays open for the time and repeat, so it reads the task as it is now. */
  function liveTask(task: Task) {
    return allTasks.find((t) => t.id === task.id) ?? task;
  }
  /** One task's time zone shows with its time in the scheduler; several tasks keep their own. */
  function pickerZone(p: { task: Task; many?: Task[] }) {
    const task = liveTask(p.task);
    return p.many
      ? {}
      : {
          timeZone: task.time_zone,
          setTimeZone: (time_zone: string) =>
            patch(task, { time_zone }, `Time zone set to ${time_zone}`),
        };
  }
  function patchDue(task: Task, next: Due) {
    if (picker?.many) {
      patchMany(
        picker.many.map(liveTask),
        (t) => dueChanges(t, next),
        next.due_date
          ? `${taskCount(picker.many.length)} scheduled for ${dueLabel(next.due_date, next.due_time)}`
          : `Date removed from ${taskCount(picker.many.length)}`,
      );
      return;
    }
    patch(
      task,
      dueChanges(task, next),
      next.due_date
        ? `Scheduled for ${dueLabel(next.due_date, next.due_time)}`
        : "Date removed",
    );
  }

  /* ---------- phone ---------- */

  if (phone) {
    const tab: PhoneTab =
      phoneScreen !== "list"
        ? phoneScreen
        : view === "today" || view === "inbox" || view === "upcoming"
          ? view
          : "browse";
    const goTab = (next: PhoneTab) => {
      // Tapping the tab already shown scrolls to the top, as on iOS. A view opened from Browse
      // (All tasks, a project) goes back to Browse instead, as a tab pops to its first screen.
      if (next === tab && phoneScreen === "list" && next !== "browse")
        return scrollTo({ top: 0, behavior: "smooth" });
      setOpenId(null);
      setSelected(null);
      if (next === "search") {
        holdKeyboard();
        setPhoneScreen("search");
      } else if (next === "browse") {
        setSearch("");
        setPhoneScreen("browse");
      } else navigate(next);
      scrollTo({ top: 0 });
    };
    const open = shown.filter((t) => !t.completed).length;
    const counted = open
      ? `${open} ${selectedProject && kindOf(selectedProject) === "list" ? "item" : "task"}${open === 1 ? "" : "s"}`
      : null;
    // Today names the day, as the iPhone app does: "Tuesday, December 8 · 7 tasks".
    const subtitle =
      view === "completed"
        ? `${shown.length} completed`
        : view === "today"
          ? [
              new Date().toLocaleDateString(undefined, {
                weekday: "long",
                month: "long",
                day: "numeric",
              }),
              counted,
            ]
              .filter(Boolean)
              .join(" · ")
          : counted;
    const viewButton = (
      <button
        className="icon-button"
        aria-label="View options"
        onClick={(e) => openMenuAt(e, listMenu().slice(2), "View")}
      >
        <MoreHorizontal size={22} />
      </button>
    );
    // Same root and the overlays in the same place as the full layout, so a rotation or a
    // resize between the two keeps an open sheet and what was typed in it.
    return (
      <div
        className={`app-shell is-phone${hosted ? " hosted" : ""}${scrolled ? " is-scrolled" : ""}${(toast || updateReady) && !quick ? " has-toast" : ""}${openTask ? " has-detail" : ""}`}
      >
        <React.Fragment key="phone">
          <PhonePage
            w={w}
            parts={parts}
            tab={tab}
            subtitle={subtitle}
            viewButton={viewButton}
          />
          <TabBar tab={tab} go={goTab} />
          {detail}
        </React.Fragment>
        {overlays}
      </div>
    );
  }

  /* ---------- full app ---------- */

  return (
    <div
      className={`app-shell ${hosted ? "hosted" : ""} ${sidebarDocked ? "" : "no-sidebar"} ${narrow ? "is-narrow" : ""}`}
    >
      <React.Fragment key="full">
        {sidebar}
        {drawer && !sidebarDocked && (
          <button
            className="mobile-shade"
            aria-label="Close navigation"
            onClick={() => setDrawer(false)}
          />
        )}
        <MainColumn w={w} parts={parts} />
      </React.Fragment>
      {overlays}
    </div>
  );
}
