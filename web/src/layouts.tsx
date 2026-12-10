// The page bodies of the phone and full layouts. Their roots stay in Workspace, shared on purpose, so a
// rotation or a resize between the two keeps an open sheet and what was typed in it.
import React from "react";
import {
  ChevronLeft,
  CircleCheck,
  Menu,
  MoreHorizontal,
  PanelLeft,
  Pencil,
  Plus,
  Search,
  Target,
  X,
} from "lucide-react";
import { kindOf } from "./api";
import { ListPie, ProjectIcon, listHidesPie } from "./ProjectIcon";
import { projectIconFor } from "./projectIcons";
import { BrowseScreen, type PhoneTab } from "./phone";
import { SelectionBar } from "./SelectionBar";
import { SearchField } from "./Sidebar";
import { store, type View } from "./routes";
import type { W } from "./workspaceContext";

/** A project's Deep think button. Lists are never goals, so they have none. */
function thinkButton(w: W, compact: boolean) {
  const project = w.selectedProject;
  if (!project || kindOf(project) !== "project") return null;
  const target = { kind: "plan" as const, project_id: project.id };
  const label = w.thinkLabel(target);
  return compact ? (
    <button
      className="icon-button"
      aria-label={label}
      title={label}
      onClick={() => w.deepThink(target)}
    >
      <Target size={20} />
    </button>
  ) : (
    <button
      className="secondary think-button"
      onClick={() => w.deepThink(target)}
    >
      <Target size={15} /> {label}
    </button>
  );
}

export type LayoutParts = {
  sections: React.ReactNode;
  status: React.ReactNode;
  bellButton: React.ReactNode;
  expiredBanner: React.ReactNode;
  detail: React.ReactNode;
};

export function PhonePage({
  w,
  parts,
  tab,
  subtitle,
  viewButton,
}: {
  w: W;
  parts: LayoutParts;
  tab: PhoneTab;
  subtitle: string | null;
  viewButton: React.ReactNode;
}) {
  const { sections, status, expiredBanner } = parts;
  const {
    coarse,
    projects,
    active,
    labels,
    counts,
    permission,
    view,
    search,
    setSearch,
    title,
    selectedProject,
    phoneScreen,
    setPhoneScreen,
    searchRef,
    navigate,
    menuFor,
    projectMenu,
    listMenu,
    openQuick,
    setProjectEditor,
    setSettings,
    setShortcuts,
    setBell,
  } = w;
  // The + and the list's menu, in one floating capsule at the top right, as on the iPhone.
  const addButton = (
    <button
      className="icon-button phone-add"
      aria-label="Add task"
      onClick={() => openQuick(phoneScreen === "browse" ? {} : undefined)}
    >
      <Plus size={22} strokeWidth={2} />
    </button>
  );
  return phoneScreen === "browse" ? (
    <BrowseScreen
      projects={projects}
      labels={labels}
      counts={counts}
      projectCount={(id) => active.filter((t) => t.project_id === id).length}
      labelCount={(l) => active.filter((t) => t.labels.includes(l)).length}
      space={w.space}
      switchSpace={w.switchSpace}
      go={(next) => navigate(next as View)}
      addProject={() => setProjectEditor("new")}
      addList={() => setProjectEditor("new-list")}
      projectProps={(p) => menuFor(() => projectMenu(p), p.name)}
      reminders={permission === "granted"}
      openReminders={(anchor) => setBell(anchor)}
      openSettings={() => setSettings(true)}
      openShortcuts={coarse ? undefined : () => setShortcuts(true)}
      status={status}
      actions={<div className="phone-actions">{addButton}</div>}
    />
  ) : phoneScreen === "search" ? (
    <div className="phone-page">
      <header className="phone-head">
        <div className="phone-bar">
          <span />
          <span className="phone-bar-title">Search</span>
          <div className="phone-bar-actions">{status}</div>
        </div>
        <h1>Search</h1>
        <div className="search-box phone-search">
          <Search size={18} />
          <input
            ref={searchRef}
            type="search"
            enterKeyHint="search"
            autoFocus
            placeholder="Tasks, descriptions and labels"
            aria-label="Search tasks"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === "Escape")
                e.currentTarget.blur();
            }}
          />
          {search && (
            <button aria-label="Clear search" onClick={() => setSearch("")}>
              <X size={16} />
            </button>
          )}
        </div>
      </header>
      {search ? (
        <main className="task-main">{sections}</main>
      ) : (
        <p className="phone-hint">
          Search task names, descriptions and labels.
        </p>
      )}
    </div>
  ) : (
    <div className="phone-page">
      <header className="phone-head">
        <div className="phone-bar">
          {tab === "browse" ? (
            <button
              className="phone-back"
              onClick={() => {
                setPhoneScreen("browse");
                scrollTo({ top: 0 });
              }}
            >
              <ChevronLeft size={24} />
              Browse
            </button>
          ) : (
            <span />
          )}
          <span className="phone-bar-title">{title}</span>
          <div className="phone-bar-actions">
            {status}
            <div className="phone-actions">
              {thinkButton(w, true)}
              {selectedProject && (
                <button
                  className="icon-button"
                  aria-label={`Edit ${kindOf(selectedProject)}`}
                  onClick={() => setProjectEditor(selectedProject)}
                >
                  <Pencil size={19} />
                </button>
              )}
              {addButton}
              {viewButton}
            </div>
          </div>
        </div>
        <h1>
          {selectedProject &&
            (kindOf(selectedProject) === "list" ||
              projectIconFor(selectedProject.icon)) && (
              <ProjectIcon project={selectedProject} size={24} />
            )}
          {title}
        </h1>
        {selectedProject && listHidesPie(selectedProject) ? (
          // The icon took the pie's place by the title, so the progress sits here.
          <p className="phone-sub has-pie">
            <ListPie project={selectedProject} size={14} />
            {subtitle}
          </p>
        ) : (
          subtitle && <p className="phone-sub">{subtitle}</p>
        )}
      </header>
      {expiredBanner}
      <main className="task-main" {...menuFor(listMenu, title)}>
        {sections}
      </main>
    </div>
  );
}

export function MainColumn({ w, parts }: { w: W; parts: LayoutParts }) {
  const { sections, expiredBanner, detail } = parts;
  const {
    wide,
    sidebarDocked,
    view,
    title,
    selectedProject,
    priorityFilter,
    setPriorityFilter,
    shown,
    setDrawer,
    setSidebarPref,
    openQuick,
    openMenuAt,
    listMenu,
    setProjectEditor,
    menuFor,
    picking,
  } = w;
  const open = shown.filter((t) => !t.completed).length;
  const noun =
    selectedProject && kindOf(selectedProject) === "list" ? "item" : "task";
  // A plain project's # is in the sidebar beside its name; the title shows a chosen icon or a list's pie.
  const mark =
    selectedProject &&
    (kindOf(selectedProject) === "list" ||
      projectIconFor(selectedProject.icon));
  return (
    <div className="main-shell">
      <header className="topbar">
        {!sidebarDocked && (
          <>
            <button
              className="icon-button mobile-menu"
              aria-label={wide ? "Show sidebar" : "Open navigation"}
              title={wide ? "Show sidebar (M)" : "Navigation"}
              onClick={() => {
                if (wide) {
                  setSidebarPref(true);
                  store("tasks.sidebar", "shown");
                } else setDrawer(true);
              }}
            >
              {wide ? <PanelLeft size={17} /> : <Menu size={18} />}
            </button>
            <button
              className="icon-button topbar-add"
              aria-label="Add task"
              title="Add task (Q)"
              onClick={() => openQuick()}
            >
              <Plus size={18} />
            </button>
            <SearchField w={w} className="search-box" placeholder="Search" />
          </>
        )}
        <span className="spacer" />
        {thinkButton(w, false)}
        {selectedProject && (
          <button
            className="icon-button"
            aria-label={`Edit ${kindOf(selectedProject)}`}
            title={`Edit ${kindOf(selectedProject)}`}
            onClick={() => setProjectEditor(selectedProject)}
          >
            <Pencil size={15} />
          </button>
        )}
        <button
          className="icon-button"
          aria-label="View options"
          title="Sort, filter and more"
          onClick={(e) => openMenuAt(e, listMenu().slice(2), "View")}
        >
          <MoreHorizontal size={18} />
        </button>
      </header>
      {expiredBanner}
      <div className="content-layout">
        <main className="task-main" {...menuFor(listMenu, title)}>
          <div className="page-title">
            <h1>
              {selectedProject && mark && (
                <ProjectIcon project={selectedProject} size={22} />
              )}
              {title}
            </h1>
            <p className="list-count">
              {selectedProject && listHidesPie(selectedProject) ? (
                <ListPie project={selectedProject} size={13} />
              ) : (
                <CircleCheck size={14} />
              )}
              {w.search
                ? `${shown.length} result${shown.length === 1 ? "" : "s"}`
                : view === "completed"
                  ? `${shown.length} completed`
                  : `${open} ${noun}${open === 1 ? "" : "s"}`}
              {priorityFilter && (
                <button
                  className="filter-chip"
                  title="Show every priority"
                  onClick={() => setPriorityFilter(false)}
                >
                  High priority
                  <X size={12} aria-label="Turn off" />
                </button>
              )}
            </p>
          </div>
          {picking && <SelectionBar w={w} />}
          {sections}
        </main>
        {detail}
      </div>
    </div>
  );
}
