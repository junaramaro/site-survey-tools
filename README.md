# Site Survey Tools for SketchUp

Property lines, lot subdivision, ground models and earthwork volumes, with real
northings, eastings and elevations.

![Ground with contours, a level pad and six footing pits](docs/ground.png)

*Ground made with the extension: imported points, a level pad and six excavated
footings. Rendered outside SketchUp from the shapes the extension creates.*

## What it does

- **Property Line** draws a boundary from bearings and distances, a CSV or DXF
  file, edges in the model, or by clicking its corners. It handles curves, checks closure
  and labels every course. Select a line to edit its sides in the table, or drag its
  sides and corners.
  A line with a side missing still works, and can be closed later: with a straight side, a
  curve, or sides you draw. Two such lines can be connected into one. Any corner can be made corner 1, at any time. Choose whether the label
  shows the name, the area, both or neither.
- **Find missing** works out up to two missing bearings or lengths of a closed lot. If two
  shapes fit, it draws both and you choose.
- **Subdivide** cuts a parcel with lines, one after the other and in any direction,
  or divides it into equal lots or lots of a set area. Afterwards, move or remove
  any line, also those around the lots, type the area of a lot, or rename it. Tick the lots that share the
  remainder, and the others keep their area. All lots stay in one group, and the ground
  under them can be sliced along.
- **Remove one lot** and choose who gets its land: a neighbour, two neighbours in equal parts,
  or nobody, for a road or a park. The other lots keep their names, numbers and areas.
- **Toposolid** makes solid ground.
  - **Draw** it with lines, arcs, circles, curves or picked edges and faces.
  - **Import** it from CSV, DXF or contour lines.
  - **Shape** it with points, split lines, contour lines, slopes and a new outline,
    or bring it up or down to a slab.
  - **Cut** it with footings, basements or any closed solid. It works out what is
    dug, what stays, overcut, backfill and soil to remove.
- **Direction lock** while drawing, slicing or dragging a corner, with the keys of
  SketchUp's line tool: Right for the red axis, Left for green, Down for along or
  square to an edge, or hold Shift.
- **Coordinates** ties one point of the model to its real position, reads the
  coordinates of any point, and places labels with styles you can change.
  Labels are attached to a corner, line, face or guide point and follow it. Text can
  keep one size on screen and on paper, for labels, bearings, names and areas.
  It also sets true north and project north, and keeps a top view scene for each.
- **Papers**: the technical description of each lot in words, a table of lots in the drawing,
  and files for Excel (CSV) and CAD (DXF).
- **Planning**: setback lines with the area you can build on, a road cut out of the lots, an
  easement marked on them, a check of the whole plan, and the bearing and distance between two points.
- **Metres or feet**, the same as SketchUp or your own choice.
- **Contours** have main and sub lines, each with its own spacing, colour, line type, tag and
  thickness in mm on paper. Elevations stand on the main ones, on all, or on none.
- **Edit Texts**, the T with a pen on the toolbar: drag a text to move it, click a bearing to put
  it on the other side of its line, double-click to type a new name, bearing or length. Texts stay
  where they were put, and can be written with or without units.
- **Scales** per scene: a plan at 1:200 and a site plan at 1:500 in one model, each with texts
  and contours that have the right size on paper.
- **Style** sets colours, line types, tags, fonts and which text shows, for lines,
  lots and contours. Styles have names and are shared between your models.

## Toolbar

<img src="docs/toolbar.png" width="251" alt="Toolbar with six buttons">

Draw Lot, Divide, Edit Lines, Edit Texts, Draw Ground and Open Panel. The first five start a tool
in the drawing, and a small box there tells the next step. A button is grey only when it has
nothing to work on. All other tools are under **Extensions > Site Survey Tools**.

**Help** is built in and works offline: press **?** at the top right of the panel, or F1.

Click the version number at the top right of the panel, or open
**Extensions > Site Survey Tools > About Site Survey Tools**, to see which version
you have.

## Panel

The panel follows what you select. With nothing selected it shows three ways to make a lot. Click
a line, lots or ground, and it shows what you can do with it. The arrow at the top left goes back.
Everything else is under **More**.

<img src="docs/window-home.png" width="420" alt="Start page: draw a lot, type the sides or open a file"> <img src="docs/window-more.png" width="420" alt="More page with papers, planning, settings and units">

## Property lines

Draw the lot, type its sides, or open a DXF or CSV file. To use edges that are already drawn, choose
**More > Lot from drawn lines**. Select a property line to see its area, name and style, and open
**Sides** to change them: type over one and press **Update property line**. The side
you type gets exactly that size, and the ones next to it follow, so the lot stays closed.
Take a side away with × and only that side goes: the others stay where they are, and the line is
open there. With **When I take a side away, join its neighbours** ticked, the lot stays closed.
**Edit lines** drags sides and corners in the model. When a line is turned with Rotate, its bearings follow.

<img src="docs/window-property-line.png" width="420" alt="Property line with its sides in the table"> <img src="docs/window-property-label.png" width="420" alt="Label settings of the selected property line">

### Draw, go on, or connect two lines

With **Draw Lot**, click the corners. Open lines have an orange dot at each end: click a dot to go
on from that line, or the dot of another line to connect the two.

| Key | What it does |
| --- | --- |
| Tab | Straight side or curve |
| Enter | Stop and leave the line open; Enter again closes it |
| Backspace | Take back the last corner |
| Esc | Start over; lines that were there stay |

### Find a missing bearing or length

Leave a box empty, or type `?`, and press **Find missing**. The lot then closes perfectly even if
another side has a mistake, so compare the result with your survey.

<img src="docs/window-missing.png" width="420" alt="Table with two missing lengths found and marked green">

## Subdividing

![The same parcel divided into equal lots, lots of a set area, and unequal lots](docs/diagram-subdivide.svg)

Select a lot and press **Divide**. For equal lots, point at the road side, type how many, and click.
Press Tab to slice by hand instead.

<img src="docs/window-divide.png" width="420" alt="Four ways to divide: equal lots, slice by hand, by numbers, or cut out a road"> <img src="docs/window-subdivide.png" width="420" alt="Lots with their names and areas, and tick boxes for the remainder">

### Remove one lot

Press **Remove** beside the lot, choose who gets its land, and see the new areas before it is done.

<img src="docs/window-remove.png" width="420" alt="Question who gets the land of Lot 2, with both neighbours sharing it chosen">

An area is exact, with true curves. SketchUp's Entity Info measures the straight
pieces it draws a curve with, so a lot with a curve shows slightly different there.
To see it, right-click the line or lots and choose **Show Area in Entity Info**. The face it needs
is made if there is none. **Face inside**, under **Label**, puts faces in or takes them away.

## Papers

| Under More | What you get |
| --- | --- |
| Technical description | The lot in words, to copy or save as text |
| Lot table | A table in the drawing, with or without bearings. It changes along with the lots and has their style |
| Save for Excel or CAD | A CSV file with every side, corner and area, or a DXF file with true curves |

Sizes in the files are in metres. To open the DXF in SketchUp, choose metres in the import options.

<img src="docs/window-describe.png" width="420" alt="Technical description of two lots"> <img src="docs/lot-table.png" width="640" alt="Three lots with their table in SketchUp">

## Planning

- **Setback lines**: type how far a building stays from the road, the sides and the back, then click
  the road side. The lines change along with the lot.
- **Road or easement**: type a width and click the two ends of the middle line. A road is cut out, and
  the lots become smaller. An easement is only marked, and the lots keep the land. For a bend, cut
  one straight part after the other.
- **Check my plan** finds open lines, overlapping lots, lots that were deleted by hand, and missing
  or double names, with a **Show** button for each.
- **Measure** gives the bearing and distance between two points.

![Three lots in SketchUp with setback lines and the area that can be built on](docs/setbacks.png)

## Drawing and shaping ground

![Split line, contour line, slope, meet slab, edit outline and points](docs/diagram-shape.svg)

<img src="docs/window-draw.png" width="420" alt="Draw panel with its drawing shapes"> <img src="docs/window-shape.png" width="420" alt="Shape panel with split line chosen">

### Contours

Right-click the ground and choose **Contour Spacing** or **Contour Style**. SketchUp draws all
its lines equally thick, so a contour with a thickness becomes a narrow flat strip on the ground.

<img src="docs/window-contours.png" width="420" alt="Contour style with colour, line type and thickness of main and sub contours">

## Cutting and backfill

Each solid can stay in the ground, be backfilled, or be kept empty. Working space,
side slopes and overcut are set per solid.

![Section through a footing: working space, side slope, overcut and backfill](docs/diagram-cut.svg)

<img src="docs/window-cut.png" width="420" alt="Cut panel with the volumes as a sum">

## Style

Select a line or lots and press **Edit style**. Colours, line type and text size are on top, with a
preview. The font, tags and the direction of texts are under **More**. To make a style of your own,
press **Make a copy**, change what you like and press **Save style**. Saving updates everything
that uses the style. **Give to selected** puts a style on other lines, and **Change selected only**
leaves the style as it is. Lots get the style of the line they are cut from. Text can fit its side,
have a height in the model, or a height in millimetres on paper at the drawing scale of the model.
If all lines look black, press **Show line colours**.

<img src="docs/window-style.png" width="420" alt="Edit style page with a preview, colours, line type and text size">

## Map coordinates

Under **More > Map coordinates**.

<img src="docs/window-north.png" width="420" alt="True north and project north">

### Coordinate labels

Under **More > Coordinate labels**, or click a label. The panel shows its style, with a sample.

- **Change some labels**: select them and choose a style from the list. Or right-click them:
  **Site Survey Tools > Style**.
- **Change all labels of a style**: press **Edit style**, change what you like, then **Save style**.
- **Make a second style**: press **Make a copy**. Tick **Give it to** to change labels that are there too.

<img src="docs/window-label-style.png" width="420" alt="A selected label with its style and a sample"> <img src="docs/window-labels.png" width="420" alt="Settings of a label style: what to show, numbers and text">

A label is always on a corner, line, face or guide point. Move that, and the label shows the
new coordinates. Move the label, and only its text moves.

### Scales of scenes

Under **More > Text size for each scene**, give a scene a scale of its own, or use
**Extensions > Site Survey Tools > Scale of This Scene**. In LayOut, set the viewport of that scene to the same scale.

<img src="docs/window-scales.png" width="420" alt="Page for text sizes with the scale of the model and of two scenes">

## Units

Under **More > Units**, choose **Same as SketchUp**, metres or feet. Projects from before 5.0 stay in
metres until you change it. Heights and coordinates are always in metres. You can type a unit
anywhere, such as `40m` or `100ft`.

## Help

<img src="docs/window-help.png" width="640" alt="Help window with its topics, a search box and a diagram of a footing">

## Install

1. Download `dist/site_survey_tools_5.1.1.rbz`. Older versions stay in the same folder.
2. In SketchUp, open **Extension Manager > Install Extension** and choose the file.
3. Restart SketchUp and open **Extensions > Site Survey Tools**.

From 4.2.0 on, install a newer version with **Extensions > Site Survey Tools > Update from
File...**, then restart SketchUp. Until the restart the old version goes on, and the panel shows
*restart* at the top right.

The extension is not signed. If it does not load, change the loading policy with
the gear icon in Extension Manager. Install it separately in each SketchUp version.

Needs SketchUp 2017 or newer.

**Updating from 2.2.0 or older on Windows:** those installers marked files as
read-only, so SketchUp cannot replace them. Close SketchUp, delete
`site_survey_tools.rb` and the `site_survey_tools` folder from
`%AppData%\SketchUp\SketchUp 20XX\SketchUp\Plugins`, then install the new version.
Your models are not affected. Later updates install normally.

## Good to know

- Save your model first, or try it on a copy.
- Check one result by hand before using areas or volumes for quantities, and have
  boundaries and technical descriptions confirmed by a licensed surveyor.
- Tested inside SketchUp 2020 on Windows with version 5.1.1: drawing, editing, connecting,
  dividing, removing lots, styles, faces, contours, scales, a LayOut PDF, units, tables, files,
  setback lines, roads, easements, measuring, the plan check and the panel. For SketchUp 2017 to 2027 the code
  was tested on Ruby 2.2, 2.5, 3.2 and 3.4, but not inside those versions.
- Plans with very many lots are slow: 150 lots took 7 to 9 seconds to make in our tests, and 12 to
  15 seconds to redraw at one scale.
- In versions before 4.10.0 on Windows, the Delete key in Edit Lines and Edit Texts erases the whole
  selected line or all the lots. Use 4.10.0 or newer, or Backspace.
- In versions before 4.11.0, new lots can get another style than the line they are cut from. Select
  them and use **Give to selected** to put that right.
- Edit a project in which a lot was removed only with 4.9.0 or newer.
- On a slow computer, leave **Detail** on Automatic: it uses fewer ground points if needed.
- Big ground takes a while and SketchUp does not respond meanwhile: about half a
  minute for ground from 20,000 points.
- Backfill deducts only solids that are in the Cut list. Solids left out are named
  under the total. The inside of a basement counts as backfill until a solid in it
  is set to "Kept empty".
- If [Solid Doctor](https://github.com/junaramaro/solid-doctor) is installed, it
  explains why a solid cannot be used for cutting.

It works beside JNR Align & Distribute and JNR Text Editor; [rule.md](rule.md) lists what they
rely on.

The `examples` folder has sample property lines as CSV files.

## For developers

To build the installer, zip `site_survey_tools.rb` and the `site_survey_tools`
folder together and rename the file to `.rbz`.

## License

Apache License 2.0. See [LICENSE](LICENSE).
