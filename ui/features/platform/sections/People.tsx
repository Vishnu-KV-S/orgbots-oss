"use client";

import { useCallback, useState } from "react";
import { platformPeople, type Person } from "@/lib/api/platform";
import { useResource } from "@/lib/hooks/useResource";
import { ArrowPathIcon } from "@/components/icons";
import {
  Btn,
  Cell,
  DataTable,
  PageHead,
  Panel,
  SearchBox,
  Tag,
  fmtDate,
  statusTone,
  useDebounced,
  type Column,
} from "@/features/panel";

const COLUMNS: Column<Person>[] = [
  { key: "who", label: "Person", render: (p) => <Cell main={p.name || p.email} sub={p.name ? p.email : undefined} /> },
  { key: "org", label: "Organization", render: (p) => p.organization },
  { key: "role", label: "Role", render: (p) => <span className="pn-cap">{p.role}</span> },
  { key: "status", label: "Status", wide: true, render: (p) => <Tag tone={statusTone(p.status)}>{p.status}</Tag> },
  { key: "joined", label: "Joined", wide: true, render: (p) => fmtDate(p.created_at) },
];

/** Every member of every organization — who someone is, and where. */
export function PeopleSection() {
  const [search, setSearch] = useState("");
  const query = useDebounced(search.trim());
  const people = useResource(useCallback(() => platformPeople(query), [query]));
  return (
    <>
      <PageHead title="People" sub="Members across every organization." />
      <Panel
        flush
        title={<SearchBox value={search} onChange={setSearch} placeholder="Search by name or email" />}
        actions={<Btn variant="ghost" icon={ArrowPathIcon} title="Refresh" onClick={people.refresh} />}
      >
        <DataTable
          rows={people.data?.people}
          columns={COLUMNS}
          rowKey={(p) => p.id}
          error={people.error}
          loading={people.loading}
          empty={query ? `Nobody matches “${query}”.` : "No members yet."}
        />
      </Panel>
    </>
  );
}
