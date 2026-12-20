# Pull request reviews

The pull requests that wait for the user's review, in the left pane, and one of them as a page in the middle, from which it can be approved. The model is Linear's Reviews (https://linear.app/changelog/2025-01-23-pull-request-reviews).

## The list

- A fourth icon at the left, GitHub's mark, with the number of waiting pull requests in red. ⌥⌘3.
- Groups that close: Waiting for your review, You're reviewing, Your pull requests, Completed (the last 10). Two lines each: number, title, author and state; then what matters most about it, and its age.
- All repositories. Those of the open project come first, the others say where they are from.
- The left pane has a width of its own for this list, because titles need more room than file names.

## The page

- A tab in front of the files. It covers the code; the selected file stays selected behind it.
- State and branches, title, author, changes, checks, reviewers, description, files, activity. The box for the answer stays at the bottom.
- A file opens as a diff in a tab of its own, read from GitHub and compared with where the branch began.
- Comment sends at once. Approve and Request Changes ask first, because they count for the author and for merging.
- An approval belongs to the commit on screen. The pull request is read again before it is sent; if its head moved, nothing is sent and the page says that there are new commits.
- Only parts that changed are drawn again, so reading and typing are not disturbed.

## Comments on lines

- A strip at the left of the gutter, only in files of a pull request: a + on the line below the pointer, a speech bubble where there are comments. Either opens a popover with the thread and a box. Selected lines are commented on together.
- Only lines in or at most 3 lines from a change, because GitHub refuses others.
- Sent at once. Collecting them into one review, as GitHub also offers, would need a draft that is kept somewhere and can be forgotten; it can come later.
- Not possible once the head has moved: the lines on screen are then those of an earlier commit. The file has to be opened again.
- Unsent text stays until the app quits.

## Approaches

- **`gh api` (chosen).** The user is logged in already, also with single sign-on, and the app holds no token and no network code. It starts a program for each question, about 80 ms of processor time.
- **Our own login (OAuth) and URLSession.** Faster by the start of a program, but needs a registered app, a token in the keychain and more to trust.
- **Fetching the branch with git.** Diffs would be local, but it writes to the user's repository and works only for the project that is open.

## Real time

Linear's server gets a webhook for every change. An app without a server cannot have that: GitHub offers no stream of events to clients. So it asks again: every 5 seconds for the page, 10 for the list, 60 for the number while nothing of it is seen, at once when the app comes to the front and after an answer. A question costs one of 5,000 points per hour. While it fails the pauses double, up to 5 minutes.

GitHub's search lags behind a review by some seconds; until it knows, the pull request is moved to You're reviewing by the app itself.

## Left out

- Resolving threads, suggesting changes, merging, assigning reviewers.
- Notifications of macOS.
- Pictures of people: they would need network code. A circle with the initial stands in.
- GitHub Enterprise and Bitbucket Data Center.

## GitLab and Bitbucket

Added later the same day. The list, the page and the comments are the same; only who is asked differs.

- **Which one** comes from the remotes: `origin`, else the first one that is known. Names from the SSH settings are resolved with `ssh -G`. A GitLab server can have any name, so `glab` is asked whether it has a login there. The icon and the words follow ("Merge Requests", `!12`). The last answer is remembered per project, so that the icon is right at once.
- **GitLab** through `glab api`, for the reasons that GitHub goes through `gh`.
- **Bitbucket** has no command line program with a login. Its API tokens need no registered app, so the user makes one and pastes it. Considered and dropped: the password that git has stored for the remote, which often lacks the scopes and was given for something else; OAuth, which needs a registered app with a secret in a public repository.
- The token is kept through `security`, not with the app's own keychain access: the app is signed ad hoc, so macOS would ask again after every build.
- Bitbucket can tell only for one repository at a time who is asked for a review, and allows about 1,000 requests per hour. So its list covers the project's repositories, and it is asked less often.
- An approval names the commit on GitHub and GitLab. Bitbucket takes none; there only the look right before it protects.
