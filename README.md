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
  curve, or sides you draw. Any corner can be made corner 1, at any time. Choose whether the label
  shows the name, the area, both or neither.
- **Subdivide** cuts a parcel with lines, one after the other and in any direction,
  or divides it into equal lots or lots of a set area. Afterwards, move or remove
  any line, also those around the lots, type the area of a lot, or rename it. Tick the lots that share the
  remainder, and the others keep their area. All lots stay in one group, and the ground
  under them can be sliced along.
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
- **Contours** have main and sub lines, each with its own spacing, colour, line type, tag and
  thickness in mm on paper. Elevations stand on the main ones, on all, or on none.
- **Edit Texts**, the T with a pen on the toolbar: drag a text to move it, click a bearing to put
  it on the other side of its line, double-click to type a new name, bearing or length. Texts stay
  where they were put, and can be written with or without units.
- **Scales** per scene: a plan at 1:200 and a site plan at 1:500 in one model, each with texts
  and contours that have the right size on paper.
- **Style** sets colours, line types, tags, fonts and which text shows, for lines,
  lots and contours. Styles have names and are shared between your models.

The toolbar starts tools directly in the drawing, and a small box there tells the next
step. A button is grey only when it has nothing to work on.

**Help** is built in and works offline: press **?** at the top right of the window, or F1.

Click the version number at the top right of the window, or open
**Extensions > Site Survey Tools > About Site Survey Tools**, to see which version
you have.

## Start page

<img src="docs/window-home.png" width="420" alt="Start page with cards such as Draw a lot, Slice a lot and Draw ground">

## Property lines

Type the courses, load a file, draw, or use edges that are already drawn. Select a property
line and its sides are in the table: type over one and press **Update property line**. The side
you type gets exactly that size, and the ones next to it follow, so the lot stays closed.
**Edit Lines** on the toolbar drags sides and corners in the model.
When a line is turned with Rotate, its bearings follow.

<img src="docs/window-property-line.png" width="420" alt="Property Line tab with the sides of the selected line in the table"> <img src="docs/window-property-label.png" width="420" alt="Label, name and corner settings of the selected property line">

## Subdividing

![The same parcel divided into equal lots, lots of a set area, and unequal lots](docs/diagram-subdivide.svg)

<img src="docs/window-subdivide.png" width="420" alt="Lots with their names and areas, and tick boxes for the remainder"> <img src="docs/window-divide.png" width="420" alt="Dividing automatically into equal lots">

An area is exact, with true curves. SketchUp's Entity Info measures the straight
pieces it draws a curve with, so a lot with a curve shows slightly different there.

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

Style has three pages: lines, texts and contours.
Saving a style updates everything that uses it. Text can fit its side, have a height in
the model, or a height in millimetres on paper at the drawing scale of the model. One
tick gives the name and area the same text as the bearings; without it they have their own font,
size and colour. Both can be level or turned.

<img src="docs/window-style.png" width="420" alt="Texts page of Style with font, size, colour and direction of the bearings, and a tick for the name">

## Coordinates

<img src="docs/window-labels.png" width="420" alt="Label type settings"> <img src="docs/window-north.png" width="420" alt="True north and project north">

A label is always on a corner, line, face or guide point. Move that, and the label shows the
new coordinates. Move the label, and only its text moves.

### Scales of scenes

Under **Coordinates > Scales**, give a scene a scale of its own, or use
**Extensions > Site Survey Tools > Scale of This Scene**. In LayOut, set the viewport of that scene to the same scale.

<img src="docs/window-scales.png" width="420" alt="Scales page with the scale of the model and of two scenes">

## Help

<img src="docs/window-help.png" width="640" alt="Help window with its topics, a search box and a diagram of a footing">

## Install

1. Download `dist/site_survey_tools_4.6.0.rbz`. Older versions stay in the same folder.
2. In SketchUp, open **Extension Manager > Install Extension** and choose the file.
3. Restart SketchUp and open **Extensions > Site Survey Tools**.

From 4.2.0 on, install a newer version with **Extensions > Site Survey Tools > Update from
File...**, then restart SketchUp. Until the restart the old version goes on, and the window shows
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
  boundaries confirmed by a licensed surveyor.
- Tested: the commands of version 3.7.7 were run inside SketchUp 2020, and text of 2 mm
  measured 2.00 mm in a LayOut PDF. What is new since 3.7.8 (drawing and closing lots, editing
  sides and corners, moving texts, main and sub contours) has so far been tested outside
  SketchUp, on Ruby 2.2, 2.5, 3.2 and 3.4, the versions in SketchUp 2017 to 2027. Other
  versions of SketchUp have not been confirmed.
- On a slow computer, leave **Detail** on Automatic: it uses fewer ground points if needed.
- Big jobs take a while and SketchUp does not respond meanwhile: about half a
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
