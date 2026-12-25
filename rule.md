# Rules for working together with other extensions

Checked by `python3 test/rules.py` before every release. The test scripts are not in this
repository. Change this list, the code and the
other extension together, or not at all.

Last compared with: JNR Align & Distribute 1.5.0, Solid Doctor 1.4.3, JNR Text Editor 0.14.0,
JNR Stair 0.4.1, JNR Railing 0.1.1, JNRAMRSU 1.0.1.

## 1. Names that others read. Never rename or change their meaning.

All are in the attribute dictionary `SiteSurveyTools`.

| Where | Name | Meaning | Read by |
|---|---|---|---|
| contour group | `owner_pid` | persistent id (number) of its toposolid | JNR Align: moves the toposolid instead |
| toposolid | `follows` | JSON; `pid` = property line, `box` = subdivision it follows | JNR Align: does not move it twice |
| any object drawn by us | the dictionary itself | "drawn by Site Survey Tools" | JNR Align: never turns or stretches it |
| model | `origin_e`, `origin_n`, `origin_z` | easting, northing and elevation of the SketchUp origin, in metres | JNR Text Editor: spot labels |

## 2. What we must do

1. Put the dictionary `SiteSurveyTools` only on objects we draw. Marks on the user's own objects
   go in another one (`SiteSurveyVoid` for solids set to Void).
2. Follow a move only after it is finished, in a transparent operation that joins the same undo step.
   Do nothing when nothing changed, so that two watchers never keep waking each other.
3. Everything stays inside the module `SiteSurveyTools`: no global variables, no changes to
   SketchUp's or Ruby's own classes, no other extension's dictionaries or settings written.
4. Never change the line type of a tag that holds other objects, and say so. The switch for line colours is for the
   whole model: change it only when the person asks, and tell what else changes.
5. Call another extension only after checking that it is there, and catch its errors.
   This extension must work the same without it.
6. Never use the texts of JNR Text Editor (`TextTypes`, `TT_TextEditor`) as solids to cut, and never attach a label to one.
7. A coordinate label is always on an element and follows it. Its arrow never moves alone.
8. Bearings run along their lines: never SketchUp text, which cannot be turned. One drawing scale for the whole model.
9. Sizes on paper mean the height of capitals in mm. Only SketchUp text in points keeps that at every drawing scale;
   JNR Text Editor's sizes hold at the one drawing scale of the text type.

## 3. What we use of others. Ask before these change.

| Extension | What we use |
|---|---|
| JNR Align & Distribute | `JNR::AlignDistribute::API_VERSION` (1 or more), `.guard(id) { \|entity, vector\| reason or nil }` |
| Solid Doctor | `JNR::SolidDoctor.open`, `::Analyzer.new(entities).run`, `::TYPES[type][:title]` |

## 4. What JNR Align may move

| Object | Allowed | Why |
|---|---|---|
| Property line, whole subdivision | yes | the ground that follows it comes along |
| Toposolid | yes | contours follow; its new place relative to its line is kept. Up or down changes its elevations, as with the Move tool |
| Contours | the toposolid moves instead | `owner_pid` |
| One lot inside a subdivision | no | lots share their lines (our guard) |
| Coordinate label | no | its arrow stays on its point, so its edges can not be lined up. The Move tool moves the text (our guard) |
| Solid that cuts the ground | yes | then use Update Cuts; the window says it changed |

## 5. Known limits

- Solid Doctor, Clean Model: leave "Objects made only of lines" off. It empties contour groups and
  property lines without a face.
- A label's arrow stays on its point when the label is moved, unless the element it is on moves too.
- JNR Text Editor 0.14.0, spot coordinates (read in its code, not run): the point measured is the end of the
  first leg, or the text itself without a leg. The Move tool moves that point too. Copies share one text, so
  they all show the coordinates of the first. Inside a moved group they are read from the group's own axes.
- Moving ground does not move the solids that cut it. Select them together.

## 6. Before each release

1. Run `python3 test/rules.py`.
2. Run the tests with `ALIGN=<folder with JNR Align's files>`, so that its real guards are used.
3. If another JNR extension has a newer version, read what it says about `SiteSurveyTools` and
   update the "Last compared with" line.
4. Run the tests on Ruby 2.2 (SketchUp 2017 and 2018), 2.5, 3.2 and 3.4, then `labelfuzz.rb`, `textstress.rb` and `perf.rb`.
   Nothing that runs while the mouse moves may read the whole ground.
   Run `helpcheck.py`: every button named in the help must exist.
5. In an empty SketchUp model: align a property line with ground on it, undo once, and check that
   both are back.
