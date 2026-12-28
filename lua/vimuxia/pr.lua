local api = vim.api
local annotations = require('vimuxia.annotations')
local core = require('vimuxia.herdr')
local M = {}

local setup = [==[
cd -- "$1" || exit 1
command -v gh >/dev/null || { echo 'GitHub CLI (gh) is not installed' >&2; exit 1; }
export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GIT_TERMINAL_PROMPT=0 NO_COLOR=1
]==]

local list = setup .. [==[
fields=number,title,url,state,isDraft
own=$(gh pr view --json $fields 2>&1) || case $own in
  'no pull requests found'* | *'not on any branch'*) own=null ;;
  *) printf '%s\n' "$own" >&2; exit 1 ;;
esac
waiting=$(gh pr list --search 'review-requested:@me' --limit 50 --json $fields) || exit 1
printf '{"own":%s,"waiting":%s}' "$own" "$waiting"
]==]

local query = [==[
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    title state isDraft viewerDidAuthor baseRefName baseRefOid headRefOid author { login }
    reviewThreads(first: 100, after: $endCursor) {
      pageInfo { hasNextPage endCursor }
      nodes { isResolved path line startLine originalLine diffSide startDiffSide
        comments(first: 100) { nodes { author { login } body } } }
    }
  } }
}]==]

local details = setup .. [==[
gh api graphql --hostname "$2" --paginate --jq .data.repository.pullRequest \
  -f query="$6" -f owner="$3" -f name="$4" -F number="$5"
]==]

-- Output is like the one of the scan in diff.lua, with the commit of the worktree as the branch.
-- The pull request can belong to another remote than origin, for example when origin is a fork.
local files = setup .. [==[
has() { git cat-file -e "$1^{commit}" 2>/dev/null; }
if ! has "$6" || ! has "$7"; then
  remote=$(git remote -v | awk -v slug="$3/$4" '{ url = tolower($2); sub(/\/$/, "", url); sub(/\.git$/, "", url)
    if (substr(url, length(url) - length(slug)) ~ "^[:/]" &&
      substr(url, length(url) - length(slug) + 1) == tolower(slug)) { print $1; exit } }')
  fetch() { git fetch -q --no-tags --no-write-fetch-head "$1" "$base" "$head"; }
  base=$6 head=refs/pull/$5/head url=https://$2/$3/$4
  fetch "${remote:-$url}" || { [ -n "$remote" ] && fetch "$url"; } || exit 1
fi
base=$(git merge-base "$6" "$7") || { echo 'No common commit with the base branch' >&2; exit 1; }
printf '%s\0repo\0%s\0%s\0%s\0%s\0' "$1" "$1" "$(git rev-parse -q --verify HEAD)" "$8" "$base"
git diff --name-status --no-renames -z "$base" "$7" -- || exit 1
printf 'end\0'
]==]

-- Output is the current head and base branch, then the file and hunk headers. Changed lines never start like them.
local hunks = setup .. [==[
gh api --hostname "$2" "repos/$3/$4/pulls/$5" --jq '.head.sha + " " + .base.ref' || exit 1
git -c core.quotePath=false diff -M -U3 --inter-hunk-context=1 --diff-algorithm=default --no-textconv \
  --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ "$6...$7" -- |
  LC_ALL=C grep -aE '^(diff --git |rename to |@@ )'
exit 0
]==]

local review = setup .. [==[
printf %s "$6" | gh api --hostname "$2" --method POST "repos/$3/$4/pulls/$5/reviews" --input -
]==]

local function notify(text, level) vim.notify('Vimuxia: ' .. text, vim.log.levels[level or 'INFO']) end

local function checked(callback)
  return function(result, err)
    if result and result.code ~= 0 then
      err = vim.trim(result.stderr)
      if err == '' then err = 'command exited ' .. result.code end
    end
    callback(not err and result.stdout, err, result)
  end
end

local function decode(text)
  local ok, value = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and value or nil
end

local function command(script, pr, ...)
  return { 'sh', '-c', script, 'sh', pr.path, pr.host, pr.owner, pr.name, tostring(pr.number), ... }
end

-- Finds the pull request of each repository's branch, and those that wait for the user's review.
function M.list(exec, repos, callback)
  local found, errors, left = {}, {}, #repos
  for i, repo in ipairs(repos) do
    exec('prs' .. i, { 'sh', '-c', list, 'sh', repo.path }, checked(function(out, err)
      found[i] = out and decode(out)
      if not found[i] then
        errors[#errors + 1] = vim.fs.basename(repo.path) .. ': ' .. (err or 'invalid reply of gh')
      end
      left = left - 1
      if left > 0 then return end
      local items, seen = {}, {}
      local function add(pr, path, own)
        if not pr or seen[pr.url] then return end
        seen[pr.url] = true
        pr.path, pr.own = path, own
        pr.host, pr.owner, pr.name = pr.url:match('^https?://([^/]+)/([^/]+)/([^/]+)/pull/')
        if pr.host then items[#items + 1] = pr end
      end
      for k, item in ipairs(repos) do add(found[k] and found[k].own, item.path, true) end
      for k, item in ipairs(repos) do
        for _, pr in ipairs(found[k] and found[k].waiting or {}) do add(pr, item.path, false) end
      end
      callback(items, errors)
    end))
  end
end

function M.state(pr)
  return pr.isDraft and 'draft' or pr.state:lower()
end

local function thread_text(thread)
  -- Comments come from other people, and control characters could leave the paste mode of a terminal.
  local lines = {}
  if not thread.line and thread.originalLine then
    lines[1] = ('(outdated, was on line %d)'):format(thread.originalLine)
  end
  for _, comment in ipairs(thread.comments.nodes) do
    local body = comment.body:gsub('\r\n?', '\n'):gsub('[%z\1-\8\11-\31\127]', ''):gsub('\194[\128-\159]', '')
    lines[#lines + 1] = ('%s: %s'):format(comment.author and comment.author.login or 'ghost', body)
  end
  return annotations.clean(table.concat(lines, '\n'))
end

-- Calls back with the details of the pull request and its changed files.
function M.load(exec, pr, callback)
  exec('scan', command(details, pr, query), checked(function(out, err)
    local data, open, comments = nil, 0, {}
    for page in vim.gsplit(out or '', '\n', { plain = true, trimempty = true }) do
      data = decode(page)
      if not data then break end
      for _, thread in ipairs(data.reviewThreads.nodes) do
        if not thread.isResolved then
          open = open + 1
          -- A range can start on the other side, and its start can be outdated.
          local first = thread.line
          if first and thread.startDiffSide == thread.diffSide then
            first = math.min(first, thread.startLine or first)
          end
          local old = thread.diffSide == 'LEFT'
          local target = annotations.target(pr.path .. '/' .. thread.path, first, thread.line, old)
          local before = comments[target] and comments[target] .. '\n\n' or ''
          comments[target] = before .. thread_text(thread)
        end
      end
    end
    if not data then return callback(nil, nil, err or 'Invalid reply of gh') end
    data.open, data.comments = open, { items = comments }
    exec('scan', command(files, pr, data.baseRefOid, data.headRefOid, data.baseRefName), checked(function(text, failure)
      callback(data, text, failure)
    end))
  end))
end

local function float(text)
  local _, win = vim.lsp.util.open_floating_preview(vim.split(vim.trim(text), '\n'), 'markdown', {
    border = 'rounded', max_width = 100, focus_id = 'vimuxia.pr', title = ' Review comments ',
  })
  -- Markdown would hide the brackets around line numbers.
  vim.wo[win].conceallevel = 0
  return win
end

function M.show_all(comments)
  if not next(comments.items) then return notify('no open review comments') end
  api.nvim_set_current_win(float(annotations.render(comments)))
end

function M.show_line(comments, path, old)
  local here = annotations.at_line(comments, path, vim.fn.line('.'), old)
  if not next(here) then return notify('no review comments on this line; press C in the changed files for all') end
  float(annotations.render({ items = here }))
end

-- Returns the version and, by file, the line ranges that GitHub accepts comments on.
local function parse_hunks(out)
  local version, ranges, path = nil, {}, nil
  for line in vim.gsplit(out, '\n', { plain = true, trimempty = true }) do
    local names, renamed = line:match('^diff %-%-git (.*)$'), line:match('^rename to (.*)$')
    if not version then
      version = line
    elseif names or renamed then
      -- Without a rename, both names are equal: a/<path> b/<path>.
      path = renamed or names:sub(3, (#names - 1) / 2)
      ranges[path] = ranges[path] or {}
    else
      local old, old_count, new, new_count = line:match('^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@')
      if old then
        local function range(start, count) return { tonumber(start), start + (tonumber(count) or 1) - 1 } end
        table.insert(ranges[path], { [true] = range(old, old_count), [false] = range(new, new_count) })
      end
    end
  end
  return version, ranges
end

local function build(items, root, ranges)
  local comments, notes = {}, {}
  local targets = annotations.sorted(items)
  for _, target in ipairs(targets) do
    local at, text = annotations.parse_target(target), items[target]
    local path = at.path:sub(#root + 2)
    local inside = at.first and vim.iter(ranges[path] or {}):any(function(hunk)
      local range = hunk[at.old]
      return range[1] <= at.first and at.last <= range[2]
    end)
    if inside then
      local side = at.old and 'LEFT' or 'RIGHT'
      local comment = { path = path, body = text, line = at.last, side = side }
      if at.first < at.last then comment.start_line, comment.start_side = at.first, side end
      comments[#comments + 1] = comment
    else
      local place = target:sub(#root + 2)
      notes[#notes + 1] = place == '' and text or ('`%s`\n\n%s'):format(place, text)
    end
  end
  return comments, notes
end

-- Publishes the annotations as one review, after a question.
function M.submit(exec, pr, data, notes, done)
  if not annotations.close_editor() then return end
  if notes.submitting then return notify('the review is being submitted') end
  local win = api.nvim_get_current_win()
  exec('submit', command(hunks, pr, data.baseRefOid, data.headRefOid), checked(function(out, err)
    if err then return notify('cannot submit the review: ' .. err, 'ERROR') end
    -- Text typed in another window would answer the question, and one letter can approve.
    if api.nvim_get_current_win() ~= win or vim.fn.mode() ~= 'n' then
      return notify('nothing was published, because you left the changed files; press P there again', 'WARN')
    end
    if notes.submitting or not annotations.close_editor() then return end
    local version, ranges = parse_hunks(out)
    if version ~= data.headRefOid .. ' ' .. data.baseRefName then
      return notify('the pull request has changed; press r, check the annotations and submit again', 'WARN')
    end
    local items = notes.items
    local comments, general = build(items, pr.path, ranges)
    local events, buttons = { 'COMMENT' }, '&Comment'
    if not data.viewerDidAuthor then
      events, buttons = { 'COMMENT', 'APPROVE', 'REQUEST_CHANGES' }, '&Comment\n&Approve\n&Request changes'
    end
    local prompt = ('Publish a review of %s/%s#%d on GitHub?\nComments on lines: %d. Notes in the review text: %d.')
      :format(pr.owner, pr.name, pr.number, #comments, #general)
    local event = events[vim.fn.confirm(prompt, buttons .. '\nCa&ncel', #events + 1, 'Question')]
    if not event then return end
    if event == 'COMMENT' and not next(items) then return notify('no annotations yet') end
    if event == 'REQUEST_CHANGES' and #general == 0 then
      return notify('GitHub needs a review text to request changes; press a on the PR line to write it', 'WARN')
    end
    local payload = { commit_id = data.headRefOid, event = event, body = table.concat(general, '\n\n') }
    if #comments > 0 then payload.comments = comments end
    notes.submitting = true
    notify('submitting the review')
    -- Leaving the changed files must not stop a request that may already be published.
    core.exec(pr.machine, command(review, pr, vim.json.encode(payload)), checked(function(_, reason, result)
      notes.submitting = nil
      if not reason then
        annotations.remove(notes, items)
        notify('review submitted: ' .. pr.url)
        return done()
      end
      -- Without a clear refusal, GitHub may have saved the review.
      if not reason:find('HTTP 4%d%d') then
        return notify('look at the pull request before you submit again, the result is unclear: ' .. reason, 'ERROR')
      end
      local reply = decode(result.stdout)
      if reply and reply.errors then reason = reason .. '\n' .. vim.inspect(reply.errors) end
      notify('cannot submit the review: ' .. reason, 'ERROR')
    end))
  end))
end

return M
