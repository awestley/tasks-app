import {
  CalendarDays,
  CircleCheck,
  Inbox,
  Layers,
  PanelLeft,
  Plus,
  Search,
  Settings,
  Tag,
  X,
} from "lucide-react";
import React from "react";
import { kindOf, type Project } from "./api";
import { ProjectIcon } from "./ProjectIcon";
import { store, viewNames } from "./routes";
import { SpaceSwitch } from "./SpaceSwitch";
import type { W } from "./workspaceContext";

/** Today's icon: a small calendar page with today's date on it, as in the native apps. */
export function TodayIcon({
  size = 18,
  className = "",
}: {
  size?: number;
  className?: string;
}) {
  return (
    <svg
      className={`today-icon ${className}`}
      width={size}
      height={size}
      viewBox="0 0 18 18"
      aria-hidden="true"
    >
      <rect
        x="1.75"
        y="1.75"
        width="14.5"
        height="14.5"
        rx="3.6"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.5"
      />
      <path
        d="M1.75 5.35A3.6 3.6 0 0 1 5.35 1.75h7.3a3.6 3.6 0 0 1 3.6 3.6v.4H1.75z"
        fill="currentColor"
      />
      <text
        x="9"
        y="13.9"
        textAnchor="middle"
        fontSize="8.4"
        fontWeight="700"
        fill="currentColor"
      >
        {new Date().getDate()}
      </text>
    </svg>
  );
}

const viewIcons: Record<string, React.ReactNode> = {
  inbox: <Inbox size={18} className="nav-inbox" />,
  today: <TodayIcon className="nav-today" />,
  upcoming: <CalendarDays size={18} className="nav-upcoming" />,
  all: <Layers size={18} className="nav-all" />,
  completed: <CircleCheck size={18} className="nav-completed" />,
};

/** The search field: a row in the sidebar, or a box in the top bar when the sidebar is closed. */
export function SearchField({
  w,
  className,
  placeholder,
}: {
  w: W;
  className: string;
  placeholder: string;
}) {
  const { hosted, search, setSearch, flat, setSelected, searchRef, listRef } =
    w;
  return (
    <div
      className={`${className}${search ? " has-search" : ""}`}
      onClick={(e) => {
        if (e.target === e.currentTarget) searchRef.current?.focus();
      }}
    >
      <Search size={16} />
      <input
        ref={searchRef}
        placeholder={placeholder}
        aria-label="Search tasks"
        value={search}
        onChange={(e) => setSearch(e.target.value)}
        onKeyDown={(e) => {
          if (e.key === "Escape") {
            setSearch("");
            e.currentTarget.blur();
          } else if (e.key === "ArrowDown" || e.key === "Enter") {
            e.preventDefault();
            const first = flat[0];
            if (first) {
              setSelected(first.id);
              (
                listRef.current?.querySelector(
                  `[data-id="${CSS.escape(first.id)}"]`,
                ) as HTMLElement | null
              )?.focus();
            }
          }
        }}
      />
      {search ? (
        <button aria-label="Clear search" onClick={() => setSearch("")}>
          <X size={14} />
        </button>
      ) : (
        <kbd>{hosted ? "/" : "⌘K"}</kbd>
      )}
    </div>
  );
}

export function Sidebar({
  w,
  status,
  bell,
}: {
  w: W;
  status: React.ReactNode;
  bell: React.ReactNode;
}) {
  const {
    hosted,
    wide,
    sidebarDocked,
    user,
    space,
    switchSpace,
    projects,
    active,
    labels,
    counts,
    view,
    search,
    drawer,
    setSidebarPref,
    navigate,
    openQuick,
    menuFor,
    addTaskIn,
    projectMenu,
    setProjectEditor,
    setSettings,
  } = w;
  const row = (p: Project) => {
    const count = active.filter((t) => t.project_id === p.id).length;
    return (
      <button
        key={p.id}
        className={view === `project:${p.id}` && !search ? "active" : ""}
        onClick={() => navigate(`project:${p.id}`)}
        {...menuFor(() => projectMenu(p), p.name)}
      >
        <span className="nav-icon">
          <ProjectIcon project={p} size={16} />
        </span>
        <span>{p.name}</span>
        <small>{count || ""}</small>
      </button>
    );
  };
  const own = projects.filter((p) => kindOf(p) === "project");
  const lists = projects.filter((p) => kindOf(p) === "list");
  const heading = (title: string, add?: () => void, addLabel?: string) => (
    <div className="sidebar-heading">
      <span>{title}</span>
      {add && (
        <button
          className="icon-button"
          aria-label={addLabel}
          title={addLabel}
          onClick={add}
        >
          <Plus size={15} />
        </button>
      )}
    </div>
  );
  return (
    <aside
      className={`sidebar ${drawer ? "open" : ""}`}
      aria-label="Navigation"
    >
      <div className="sidebar-top">
        {wide && (
          <button
            className="icon-button"
            aria-label="Hide sidebar"
            title="Hide sidebar (M)"
            onClick={() => {
              setSidebarPref(false);
              store("tasks.sidebar", "hidden");
            }}
          >
            <PanelLeft size={17} />
          </button>
        )}
      </div>
      <SpaceSwitch space={space} change={switchSpace} />
      <div className="sidebar-scroll">
        <button
          className="quick-add"
          title="Add task (Q)"
          onClick={() => openQuick()}
        >
          <span className="quick-add-plus">
            <Plus size={13} strokeWidth={3} />
          </span>
          Add task
        </button>
        {sidebarDocked && (
          <SearchField w={w} className="sidebar-search" placeholder="Search" />
        )}
        <nav>
          {(["inbox", "today", "upcoming", "all", "completed"] as const).map(
            (item) => (
              <button
                className={view === item && !search ? "active" : ""}
                onClick={() => navigate(item)}
                key={item}
                {...(item !== "completed" && menuFor(() => addTaskIn(item)))}
              >
                <span className="nav-icon">{viewIcons[item]}</span>
                <span>{viewNames[item]}</span>
                <small>
                  {(item !== "upcoming" &&
                    item !== "completed" &&
                    counts[item]) ||
                    ""}
                </small>
              </button>
            ),
          )}
        </nav>
        {heading("My projects", () => setProjectEditor("new"), "Add project")}
        <nav aria-label="My projects">
          {own.map(row)}
          {!own.length && (
            <p className="sidebar-hint">
              Add one with +, or type #Name in quick add
            </p>
          )}
        </nav>
        {heading("Lists", () => setProjectEditor("new-list"), "Add list")}
        <nav aria-label="Lists">
          {lists.map(row)}
          {!lists.length && <p className="sidebar-hint">Add one with +</p>}
        </nav>
        {heading("Labels")}
        <nav aria-label="Labels">
          {labels.map((l) => (
            <button
              key={l}
              className={view === `label:${l}` && !search ? "active" : ""}
              onClick={() => navigate(`label:${l}`)}
            >
              <span className="nav-icon">
                <Tag size={16} className="nav-label" />
              </span>
              <span>{l}</span>
              <small>
                {active.filter((t) => t.labels.includes(l)).length || ""}
              </small>
            </button>
          ))}
          {!labels.length && (
            <p className="sidebar-hint">Type @label in quick add</p>
          )}
        </nav>
      </div>
      <div className="sidebar-bottom">
        {status}
        <div className="sidebar-foot">
          <button
            className="sidebar-settings"
            aria-label="Settings & integrations"
            onClick={() => setSettings(true)}
          >
            <span className="nav-icon">
              <Settings size={17} />
            </span>
            Settings
          </button>
          {bell}
          {!hosted && (
            <button
              className="account-button"
              aria-label="Open settings"
              title={user.name}
              onClick={() => setSettings(true)}
            >
              {user.name.slice(0, 1)}
            </button>
          )}
        </div>
      </div>
    </aside>
  );
}
