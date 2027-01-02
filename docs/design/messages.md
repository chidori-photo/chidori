# Messages and details

Part of [DESIGN.md](../../DESIGN.md#layout).

## Messages

**Messages:** what is about the open folder, the result of what the user just did and the progress of an order share one matte area below the window's toolbar.
**It lies over the upper edge of the grid**, together with the filter bar, so no photo moves (The Still Photos Rule).
At the very top of a folder, a new message covers a part of the first row until the user scrolls up; a folder that opens with one starts below it.
No click goes through to a photo.
A message and the filter bar slide out from under the window's toolbar within 180 ms, go back within 120 ms, also if another one comes at that moment, and only fade with Reduce Motion.
In Loupe view they stand above the photo and come and go at once, because nothing covers the large photo.
Where a folder has no photos to show, the text that says so stands below them.
It says if they are in the subfolders or if those aren't indexed yet, with the button that helps: Show Photos in Subfolders or Index Folder.
When a button that had the keyboard goes away with them, the photos take it.
An order that takes a while says whether the photos are being shuffled or sorted.
When a folder opens, the photos of the one from before stay until the new ones are there.
After half a second, the progress takes their place instead of a line here.
The controls in view that are about those photos are disabled from then on, not before, so they don't flicker when a folder is ready at once.
Either way it fades in.
Each has a line of its own with its buttons and Dismiss (The Dismiss Rule), and a symbol for its kind (The Message Kind Rule).
Together they take at most 40 percent of the height and scroll beyond that.
In a low window they take less, so that a full row of photos of the default size stays in view at every width.
Without any, the area is gone.
Selecting a photo never adds or removes one.
After undo or redo there is one only if none of the changed photos is in view, or if some were left out; VoiceOver says what was undone each time.
For the label of a folder, a smart collection or a collection folder there always is one, because its row can be out of view: with its name, or with the reason why it was left out or can't be undone by now.
For several folders it has their number instead.
A change of keywords gets one while the panel that shows them is hidden.
Adding keywords gets one with the panel too if it reached 100 photos or more, or some that weren't in view: it takes the place of a question, so it stays when another folder opens ([decision 0021](../decisions/0021-keywords-in-the-catalog.md)), so the number of photos comes first, and then how many of them weren't in view.
It has Undo, for that change only, stays when another folder opens, and is gone with the next one.
Labels, ratings and taking a keyword away overwrite something, so they ask before that many photos.
After a folder got a new name outside chidori, one says which smart collections find fewer photos because of it: the old and the new name, up to three collections with how many fewer, Open and Edit Rules, as menus if there are several, and Dismiss. It changes or goes with the rules of the smart collections.
If some of the selected photos have changed on the NAS, none gets a label, rating or keyword, and the message says how many of how many those were and that they are no longer selected ([#1390](https://github.com/nledford/chidori/issues/1390)).
One button makes the same change for the photos that are still selected, and its title says what that is and for how many: Label the Other 57, Rate the Other 57, Add to the Other 57.
It is there only as long as these photos are what the user has in front of him: once he selects something else or chooses another filter or order, it is gone for good and the message stays; with another folder, both go.
A message that names several refused keywords has none, because the button would add only the last.
There is no number and no button either while nobody knows how many changed, as before chidori has checked the folder of a picture that shows another file, or with a single photo.

## The Message Kind Rule

Every message says what kind it is, with a symbol in the color of the text.
The window lists the kinds in this order, and messages of one kind in a fixed one:

| Kind | Symbol | Means |
|---|---|---|
| Danger | `exclamationmark.octagon` | Labels could be lost. So far only: the catalog is damaged |
| Volume away | `externaldrive.badge.xmark` | The volume isn't mounted, or doesn't answer |
| Problem | `exclamationmark.triangle` | Something didn't work, or only partly, such as when files were left out |
| Waiting | `clock`, or a spinner for an order | It goes on by itself |
| Note | `info.circle` | Nothing is wrong, also when nothing changed |
| Done | `checkmark.circle` | Something the user asked for is finished |

A danger is in view as soon as it arrives, even if the user has scrolled in the messages, and has no Dismiss while it lasts.
Its symbol is larger and bolder than the others, because a small octagon looks like the circle of a note.
The settings show it first in its section, with the same words and buttons.
If there is no library, because the catalog is too damaged to be opened or read, the window shows it in the place of the library.
It then says only how to get the labels and keywords back, because nobody can go on there.
A message that arrives never takes the keyboard from a button of another one.
VoiceOver says a danger before other news and begins with "Urgent".
Before a problem or a note it always says "Problem" or "Note", once and whatever the text is, because names in a text can have any words.
The other kinds have no word of their own, so their texts have to say what is going on, what is done, or that the volume is away.
Of a message that changes, it says only what is new.

## The Details First Rule

Above the photos stands only what matters there: what is about the open folder or smart collection, and the result of what the user just did.
That includes what a folder's new name, given outside chidori, takes from smart collections.
What is wrong with the library as a whole, such as folders that couldn't be read, names in two spellings or a missing backup, is in the details, which begin with it.
It has no Dismiss there and goes once it is solved.
The arrow keys go through the folders as soon as the details open, `Return` opens the highlighted one, and `Esc` closes the details before it dismisses a message.
Two are above the photos all the same: a danger, and the volume that is away or doesn't answer.
There is no second place for problems, no history and no marks for what was read.
If a backup that the user asked for fails, the details open and say why, until the next backup or attempt in that folder.
Otherwise a NAS that is only away is no problem before a backup is overdue.

## The Dismiss Rule

Every message has Dismiss.
Two have none, because the user has to act on them for as long as they are true: a danger, and the volume that is away.
A volume that doesn't answer has none either, and no other button: chidori tries again by itself, and the message goes once the NAS answers.
It is the only message about that: what a check, a folder listing or an index job said about the same waits behind it.
Once the NAS answers, those of a check and a listing are gone, and the job's is there, because the job has to be resumed.
No message asks to connect a volume that is mounted.
The progress of an order has Cancel instead.
A result of what the user just did is gone for good, and only there does `Esc` press Dismiss.
A message about a folder leaves `Esc` to the selection, the text fields and Loupe view, because nearly every folder of a library that is partly indexed has one.
Without the mouse it goes with Dismiss Message about This Folder in the Library menu, or with `Tab` and `Space` if Keyboard Navigation is on in System Settings.
It stays away, also in other folders and after a relaunch, until the same happens to that folder again; then it comes back once.
chidori remembers which folder it was, what was wrong and when it failed, never the text, because that changes while indexing runs.
After a new start or a restored backup, it remembers none of that, because the catalog is another one.
That a filter can't find everything yet is about the filter: it stays away in that folder until the filter changes or chidori quits.
A folder without photos then says it in their place instead, so that it never looks empty.

## The One Line Rule

One problem has one line: what is wrong, and what can be done now.
While something can't be done, its button isn't there and the line says when it can.
A second line that explains a gray button is wrong.

## The Try Again Rule

Advice names a command by its title, such as Check for Changes, or says what to do in the window, such as expanding a folder again.
If the same can work the next time and chidori knows what it was, the message has Try Again, always with these words and never Retry.

- **It repeats exactly what failed,** with the order, the settings and the seed from then, and never for a folder or photo that the user has left.
  A message about a photo stays when another one is selected, but loses the button.
- **A second failure is a new message,** shown and said again.
- **There is none for labels, ratings and keywords,** because the selection can be another one by then ([S9](../ARCHITECTURE.md#system-invariants)).
  The text says what to do.
  If some of the photos have changed, there is a button for the others instead, with their number, which goes as soon as the selection is another one ([above](#messages)).
- **There is none if something else has to happen first,** such as a check for changes after a file wasn't found.
- **For photos below which it says why they failed,** it is in their [context menu](menus.md#photos) and the Photo menu, with the same words as beside the large photo.
  The user chooses it there himself, so it is also there for a damaged photo, whose file he may have replaced, and the reason isn't said again if it is the same.

## The Status First Rule

The part of the settings about backups begins with one message about whether the catalog is backed up, in every place that is on: when that was, or what is wrong.
A copy in iCloud Drive counts only once macOS has uploaded it.
The message has the kinds and symbols from above, and what it says about a place isn't repeated below.
Each place shows its new backup, or what went wrong, as soon as that is known, also while the other one isn't done yet, and a finished upload shows by itself.
VoiceOver says the result once, when both are done.
Then come the buttons, below them the progress of a backup that is being made (The Progress Rule), and a group for the folder on the volume and one for iCloud Drive.
Each begins with its switch.
What chidori remembers of a place that is off stays below it, but such a place never causes a message; only if both are off, the first message says that the catalog isn't backed up.
Explanations stand below their group, not in rows.
The last seven days have words instead of dates there (today, yesterday, 3 days ago), with the full date in the tooltip, and so has the line about the last backup in the details of the library.
The problems there have full dates, because VoiceOver would say one again each time the words change.

## The Progress Rule

A bar shows how far something is that can take minutes, and one line below it says what chidori does now and about how long it still takes: “Sending to the NAS · About 3 minutes left”.
So far, only a backup has one, the same in the settings and in the details.
The bar is the system's, in its blue, and covers all of the work.
It never goes back, is never full before the end, and goes from one percent to the next without motion, as in the Dock.
Its row is there from the beginning of the work to its end, so nothing below it jumps.
While nobody can say how far the work is, as at first or after a problem, the system's bar moves without a number, and the line only says what is being made.
The time is rounded, never in seconds, and changes rarely.
There is none until the speed is steady, while nothing gets done, and where nobody can know it, as for what macOS uploads.
A button beside the bar that started the work is gray and never has a spinner.
Number and time go at once when the work doesn't work out or isn't wanted anymore.
VoiceOver reads the line, with the percentage, when its user goes there, and never by itself.

## The What Goes On Rule

After the problems, the details say what chidori is doing, each kind of work in a part of its own, a backup first ([#1047](https://github.com/chidori-photo/chidori/issues/1047)).
Work on the library has one line for each of these, in this order: what it is and, if that isn't clear, what it is good for; how far it is; the folder it is in.
Then come how much is indexed and the buttons for what can be done, also the one that stops the work ([window.md](window.md#the-windows-toolbar)), and always last when the catalog was last backed up, unless a problem above says so.

- **Only numbers that chidori knows:** folders for an index job or a check, and photos while it reads those, without a total.
  A count that is 0 isn't there, nor is a volume that is mounted.
- **The folder, never the photo,** because several photos are read at once.
  It changes at most once a second.
  A path that is too long loses its middle, but not the name of the folder.
- **While it waits, the line of the folder says for what:** thumbnails, the NAS or the open folder.
- **Both lines have their place from the beginning,** also while there is nothing to say, so that nothing jumps.
- **The window's subtitle** says none of this, except how far an index job is that the user started.
  The symbol of the details turns for all of it, also for a backup, but [not while chidori reads photos by itself](window.md#the-windows-toolbar).

## The Safe to Move Rule

Below the open folder, the details say whether it can be moved or renamed outside chidori without losing labels, ratings or keywords ([#1055](https://github.com/chidori-photo/chidori/issues/1055)).
There are no badges for that on thumbnails, because fingerprints are chidori's own bookkeeping.

- **It says "Safe" only if that is certain** for every labeled photo in the folder and everything inside it ([decision 0017](../decisions/0017/safe-to-move.md#safe-to-move)).
  Otherwise it says "Don't move or rename it yet", and what is missing, with a number.
  "Yet" is left out if waiting and reading don't help. Then only the reasons for that are there, and no button.
- **"Safe" says its limits:** within the library, or within the indexed folders if some aren't indexed, when the folder was last checked, and what doesn't move along: color labels of folders if they move to another folder, and the rules of smart collections about the folder.
  Of these collections, it names three at most. It never says "only", because there can be more.
- **One button** does what is missing, named after it: Read Them Now, Check Now or Try Again.
  There is none if a check changes nothing, such as for a folder that couldn't be read elsewhere or waits for an index job.
  It is gray while it can't help now, and the reason stands beside it, so that nothing jumps.
  During the check, the part above says what goes on.
- **For the root folder,** the line is about the folders in it. chidori can't follow the root folder itself.
- **A folder without labeled photos** has a line only if something else stays behind: "If you move it to another folder, the color label of 1 folder doesn't move along".
  With another name in the same place, chidori recognizes the folder itself ([decision 0017](../decisions/0017/missing-files.md#renamed-folders)).
  If the folder has nothing to compare, such as an empty one, the line begins with "If you move or rename it".
- **It counts only while the details are open,** in the background, and with breaks that are ten times as long as the counting.
