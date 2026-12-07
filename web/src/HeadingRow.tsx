// A heading inside a project or list: its name in the project's color, a menu and a thin line below.
import React, { useState } from "react";
import { MoreHorizontal, Plus } from "lucide-react";
import type { Heading } from "./api";

/** A one-line name field: Enter or leaving it saves, Escape cancels. */
export function InlineName({
  initial = "",
  save,
  cancel,
}: {
  initial?: string;
  save: (name: string) => void;
  cancel: () => void;
}) {
  const [text, setText] = useState(initial);
  const done = () => {
    const name = text.trim().slice(0, 100);
    if (name && name !== initial) save(name);
    else cancel();
  };
  return (
    <input
      className="heading-input"
      aria-label="Heading name"
      placeholder="Heading name"
      maxLength={100}
      autoFocus
      value={text}
      onChange={(e) => setText(e.target.value)}
      onBlur={done}
      onKeyDown={(e) => {
        e.stopPropagation();
        if (e.key === "Enter") {
          e.preventDefault();
          done();
        } else if (e.key === "Escape") {
          e.preventDefault();
          cancel();
        }
      }}
    />
  );
}

export function HeadingRow({
  heading,
  color,
  renaming,
  rename,
  stopRenaming,
  openMenu,
}: {
  heading: Heading;
  color: string;
  renaming: boolean;
  rename: (name: string) => void;
  stopRenaming: () => void;
  openMenu: (e: React.MouseEvent) => void;
}) {
  return (
    <h3 className="heading-row" style={{ color }}>
      {renaming ? (
        <InlineName
          initial={heading.name}
          save={(name) => {
            rename(name);
            stopRenaming();
          }}
          cancel={stopRenaming}
        />
      ) : (
        <span className="heading-name">{heading.name}</span>
      )}
      <button
        className="icon-button heading-menu"
        aria-label={`${heading.name} options`}
        onClick={openMenu}
      >
        <MoreHorizontal size={16} />
      </button>
    </h3>
  );
}

export function AddHeading({
  adding,
  setAdding,
  add,
}: {
  adding: boolean;
  setAdding: (adding: boolean) => void;
  add: (name: string) => void;
}) {
  return adding ? (
    <div className="add-heading is-editing">
      <InlineName
        save={(name) => {
          add(name);
          setAdding(false);
        }}
        cancel={() => setAdding(false)}
      />
    </div>
  ) : (
    <button className="add-heading" onClick={() => setAdding(true)}>
      <Plus size={16} /> Add heading
    </button>
  );
}
