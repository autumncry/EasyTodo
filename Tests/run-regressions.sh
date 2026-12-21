#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/easytodo-regressions.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cd "$project_dir"

sources=(
    EasyTodo/Models/Models.swift
    EasyTodo/Models/SeedLoader.swift
    EasyTodo/Shared/TaskTags.swift
    EasyTodo/Shared/SmartList.swift
    EasyTodo/Shared/WidgetSnapshot.swift
    EasyTodo/Shared/ItemActions.swift
    EasyTodo/Shared/TaskSchedule.swift
    EasyTodo/Shared/ItemOrdering.swift
    EasyTodo/Shared/SidebarOrganization.swift
    EasyTodo/Sync/SyncSnapshot.swift
)

# Bundle the real seed and isolate UserDefaults from the installed app and other test runs.
mkdir -p "$scratch/preferences"
for suite in ScheduleChecks CompletionRegression SyncRegression SeedRegression SidebarOrganizationChecks ArchiveListChecks HierarchyChecks OrderingChecks TagChecks WidgetChecks; do
    contents="$scratch/$suite.app/Contents"
    mkdir -p "$contents/MacOS" "$contents/Resources"
    cp EasyTodo/Resources/seed.json "$contents/Resources/"
    plutil -create xml1 "$contents/Info.plist"
    plutil -insert CFBundleExecutable -string "$suite" "$contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "local.easytodo.tests.$suite" "$contents/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$contents/Info.plist"
    suite_sources=("${sources[@]}")
    if [[ "$suite" == WidgetChecks ]]; then suite_sources+=(EasyTodo/Shared/WidgetPublishing.swift); fi
    if [[ "$suite" == HierarchyChecks || "$suite" == ScheduleChecks ]]; then suite_sources+=(EasyTodo/Views/SchedulePicker.swift EasyTodo/Views/TaskHierarchyAppearance.swift EasyTodo/Views/TagPicker.swift EasyTodo/Views/DraftCard.swift); fi
    xcrun --sdk macosx swiftc -parse-as-library "${suite_sources[@]}" "Tests/$suite.swift" -o "$contents/MacOS/$suite"
    CFFIXED_USER_HOME="$scratch/preferences" "$contents/MacOS/$suite"
done
