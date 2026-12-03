---
name: itl-user-guides
description: Look up user guides in corporate 1C:DO for questions about using or configuring PM4 or PM5, or to read a supplied 1C:DO card. During development or planning, use it for a specific user-facing step or documented acceptance criterion. Use the current branch for implementation and debugging questions.
---

# User guides in 1C:DO

Run the helper from the project root. Add the product, PM4 or PM5, and edition or release to the query when known.

```powershell
& .\.agents\skills\itl-user-guides\scripts\find-user-guide.ps1 -Query 'Как настроить 1С:Аналитику для PM5?'
& .\.agents\skills\itl-user-guides\scripts\find-user-guide.ps1 -NavigationLink '<ссылка на карточку 1С:ДО>'
```

Start with the three search hits. Use `-Mode exact` for a known title, quoted phrase or identifier. If the hits lack needed detail, pass the relevant `navigation_link` and `file_id` as `-NavigationLink` and `-FileId`. With a supplied link, read that card directly. Use `-Offset` or `-Cursor` only when more evidence is needed.

Check PM4 or PM5 and the edition against the source. Use archived versions for historical questions. If the matching instruction or version cannot be confirmed, say so and continue with sources relevant to the task. Cite the navigation link.
