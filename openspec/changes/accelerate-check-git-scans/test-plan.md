# Verification plan

1. Measure a previously accepted ordinary, unfiltered vatest check. Attribute each file read, keeping identity checks in place. Compare repeated reads on a copy of the real index, disabling optional index writes on the candidate.
2. Compare path sets in a disposable Windows repository with spaces and Cyrillic. Include staged and unstaged changes, edits cancelled on disk, ignored descendants, outside-scope paths, nested rules, new and deleted paths, directory replacement, intent-to-add, renamed files and unknown records. Verify that fallback remains strict. Test new edits between reads and unchanged real index bytes.
3. Deploy the measured package through the workflow owner with only vatest in the branch rollout. Repeat the same unchanged check after adoption and a reversible publication-feature edit. Restore exact bytes and require current acceptance without profiling. Keep setup and recovery separate. Aim for 60–120 seconds unchanged and report misses. Do not remove checks to meet a timing target.
4. Validate the OpenSpec change and focused Pester suites. Register the coherent change in the develop queue without publication.
