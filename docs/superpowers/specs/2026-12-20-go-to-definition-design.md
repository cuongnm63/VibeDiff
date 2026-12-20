# Go to definition

⌘-click on a name or on the path of an import goes to where it comes from, as in WebStorm.

## What it does

- Holding ⌘ underlines the name below the pointer when it leads somewhere. A click goes there; other clicks stay as they were.
- The path of an import, an export, `require`, `import()` or a mocked module opens the file.
- An imported name opens the file that defines it, at the definition. Files that only pass a name on are followed, also in a circle. When the name is not found, the file opens at its top.
- A name of the same file goes to its definition, the innermost one that can be seen from there. The mode stays; another file opens in full file mode at the line, as from a search.
- `ui.Button`, `Color.Red`, `api.load()`, `this.add()` and `styles.header` go to the member when the owner is known. Otherwise every class method of that name counts: one is opened, several are listed.
- On a definition itself it lists the usages.
- ⌥⌘← and ⌥⌘→ go back and forward through the places that were left this way, also from the list of usages.

## How a path is found

1. A relative path, with the endings and `index` files that are left out; `./a.js` also means `a.ts`.
2. `paths` and `baseUrl` of the `tsconfig.json` or `jsconfig.json` files from the folder of the file upwards, with `extends` and `references`.
3. `node_modules`: a link into the project is a package of its own, where the source is preferred to what was built. Anything else is a package from outside, and a message says so.
4. An alias that only a bundler knows, such as `@/ui/Card`: the file whose path ends like that, the nearest one of several.

## Approaches

- **The syntax trees and the imports (chosen).** They are there already for colors and usages, need no process and no memory while nothing is clicked, and work in a project without `node_modules`.
- **`tsserver`.** It knows every type, also of packages, but takes hundreds of MB and seconds to start, against an app that exists to be light.
- **Searching for the name in the project.** Simple, but wrong wherever two files use the same name.

## Left out

- Types: what a value is an instance of, the props behind a JSX attribute, global names.
- Going into installed packages.
- Removed lines and files from the git log: the project around them is another one.
- `@import` and `@use` in style sheets.
