# Changelog

## 1.3.0

- **Pin items so they are always in the same place.** Alt+right-click an item in your bags, such as your Hearthstone, to pin it, and again to unpin it; middle-click unpins too. The game does nothing on an Alt+right-click, so the item is not used, sold or put in the bank. Pinned items go in **Pinned**, a new category first in the bags, in the order you pinned them, never sorted. A pinned item you have none of, potions used up or a Hearthstone in the bank, keeps its place as a faded icon with 0, so the pinned items after it never move. Drag Pinned's title, as any category's, to put your pinned items anywhere in the bags. To pin an item you can also drop it on Pinned's title, or on the **+** in its box on the options' Categories page. Each character pins its own, and the bank and the mail keep their usual categories.
- **Move a category by dragging its title.** Drag a category's title onto another category and it takes that one's place. Let go over New and it goes first, over the free space and it goes last. While you drag, its name follows the mouse and the category whose place it will take is outlined. **Move up** and **Move down** in a title's right-click menu now pass over the categories the window does not show, so every click moves it. They used to trade places with the next category in the list, which often had nothing in it, so a click could seem to do nothing.
- **Recipes you can learn are no longer red.** Knapsack asked the game whether a recipe could be used, and the game said no to recipes your character could learn. Now the recipe's tooltip decides, as for gear, and only the recipe's own red lines count: a profession, skill, specialization or reputation your character lacks, or "Already known". The item a recipe makes is in its tooltip too, and its level or armor type no longer makes the recipe red. Class books, such as a Codex, are red when they are for another class or a higher level. The red follows along while the bags are open: a skill-up, a reputation standing reached or a specialization learned takes it away from the recipes that asked for it, and a spell learned turns the other books for it red.

## 1.2.0

- **Find shows what your characters have on.** Each character's equipped gear is a place of its own in Find, before their bags. For the character you are playing it is what you have on right now; your other characters' gear shows once you have logged in with them. Gear you have on counts as worn, and as soulbound if it binds.
- **Put items in a category from the options.** A category is only in the bags once something is in it, so a new one without rules had no title to drop items on. On the Categories page, a box under the rules shows the items dropped into the category: drag an item from your bags onto its **+**, or onto the category's name in the list, to put it there, and right-click one in the box to take it out. **Category settings...** in a title's right-click menu now opens on that category.
- **No more lost clicks while selling or banking.** Selling items one after another, or moving them to and from the bank, a click within a second or so of the last one could do nothing: each change drew the bags again, and that dropped a click under way. The bags are now drawn again in place, so every click lands.
- **Stacks show one by one at a merchant**, as at the bank and the mailbox, so each sells with one click. A merged tile sold one stack, and the next click on it did nothing until it was drawn with the next stack.

## 1.1.1

- **The open bags and bank follow every change again.** Since Forever's patch of November 20 the game can leave out the realm's name. Knapsack then could not tell which character you were playing, so it saved nothing and the open windows stopped changing: a sold item stayed, and gear you put on kept its old icon. Now your character keeps its own record without the realm, even when another of your characters has the same name on another realm.
- **The tooltip of Keep items in place while a window is open** now says where an item that comes in goes: into an empty slot in its own category, else into Just added.

## 1.1.0

- **Sort by price.** **Sort items in a category by** can now sort by what each whole stack is worth, most or least valuable first. **Price to sort by** picks the vendor price, or the auction price from Auctionator or TradeSkillMaster; an item they have no price for uses its vendor price, and its tooltip says so. As in Junk, each item shows its price and each category title its total. **Show the price on each item** turns off the prices on the items, and the totals stay. BoE and BoU marks move to the top corner to make room, and a thousand gold or more shows as 1.5k.
- **Gear you have worn** has a small green check in the corner, so gear you keep for another set stands out from gear you only picked up. Copies are told apart: of two of the same sword, only the one you wore is marked, and its tooltip says "You have worn this." Gear in an equipment set counts as worn too. Gear you wore before this version counts once you put it on again. **Mark gear you have worn** turns the check off.
- **Worn gear in searches and your own categories.** The search keywords `worn` and `unworn` find either kind, and a category of your own can take only gear you have worn, or only gear you have not, with its new **Worn** rule: a ready-made list of gear to sell.
- **Equipment Sets**, a new category first in the bags, holds the gear of your equipment sets, so it never mixes with gear to sell, not even grey gear in Junk. On Forever these are the game's own sets, made in the character sheet's Equipment Manager or with ItemRack Forever, which keeps its sets there. On Anniversary they are ItemRack's sets; an ItemRack set takes the very item saved in it, with its enchant and gems. Your bank and your other characters' bags show it too, once Knapsack has seen them with this version. Your own categories and items dropped on a title still come first, and it can be hidden like any category. If you had moved Equipment, the new category goes just before it.
- **Nothing moves under the mouse while the bags are open.** 1.0.1 kept a gap where an item left, but icons could still move as other things changed. Now:
  - **Loot** landing in the bags, such as a disenchant's dust, moves nothing. A stack it lands on stays where it is and glows.
  - **An item that comes in** takes the first empty slot in its own category, so potions you buy go where the old ones were. Otherwise it goes in **Just added**, a new section at the very end, into an empty slot there if it has one. A category's title menu (at the bank or a mailbox) moves its items in Just added too.
  - **Levelling up**, or changing specialization, no longer rearranges the bags.
  - **The free space** no longer disappears when the bags are full: it shows 0, so opening a clam to free a slot just turns it into 1.
  - **The window grows downward** while it stays open. It used to grow upward from its bottom-right corner, which moved every icon whenever a row was added. Near the bottom of the screen it scrolls instead, and closing it puts it back where you left it.
  - **Categories keep their width**, so a title whose count or total changes no longer slides the categories beside it, and Just added starts a row of its own.

## 1.0.1

- **Forever is told apart by its interface number.** A Forever update changed its project ID, and Knapsack took Forever for a Classic client, with errors at login.
- **Items keep their places** while the bags or bank stay open: an item you sell, deposit or use up leaves a gap instead of the rest moving. Closing the window tidies up. Turn it off with **Keep items in place while a window is open**.
- **The bank, mail, guild vault and Find windows** show their name in the header, after the character menu.

## 1.0.0

- First release.
