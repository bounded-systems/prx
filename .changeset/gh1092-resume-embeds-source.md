---
"@bounded-systems/prx": patch
---

`prx plan session <unit> --resume-from-draft` now hands the pinned issue to the
planner along with the partial draft, and refuses to run when no source is
pinned, the same as a fresh headless plan (#1092).
