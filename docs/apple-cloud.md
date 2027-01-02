# Descriptions by Apple's Cloud Pro

Under **Settings…**, AI, **Described by** picks who describes recorded screens: OpenRouter, the default, or Apple Cloud Pro. The switch above it rules
both. With Apple picked no picture goes to OpenRouter and no OpenRouter key is read for descriptions; neither stands in for the other.

**Pictures of your screen leave this Mac** for Apple's Private Cloud Compute, which by Apple's word keeps nothing and shows nothing to Apple.

## The shortcut

Skymac may not call the model itself, so a shortcut of yours does it. In Shortcuts, make one with a single action, **Use Model**: set it to
**Cloud Pro** and give it the **Shortcut Input**. Then pick it on the AI page and press **Test**, which sends one picture that skymac draws itself.

Whoever can change that shortcut can change where your pictures go, and skymac cannot see what is in it.

## What is sent

The same screens as to OpenRouter: excluded apps and password managers never, near-identical screens once, 1280 pixels on the long side. With each
batch of 5 go app names, window titles and web addresses (without queries), in the prompt. They are in a folder that only you can open for as long
as the run takes, and what a crash left is deleted at the next start.

## When

Every run of a shortcut shows on the screen, so with **Only while I'm away** (on to begin with) a request goes out only when there has been no
key, click or pointer movement for 5 minutes, or the screen is locked. Being on power does not count. While another app keeps the display awake
and sound plays, as in a film or a call, you count as there unless the screen is locked. Without sound you do not: a tool like Amphetamine keeps the
display awake all day. So 5 minutes of a silent film or of a slide show without a click count as away. It also waits in Low Power Mode, when the Mac is hot or short of memory,
and on a low battery. This is looked at again right before each request, so the first touch stops the next one; one on its way may finish. Looking
for the shortcut waits too. The AI page and **Test** work at any time.

## In which order

The last 72 hours first (never tried, then those described on this Mac only), then older ones, newest first, then retries. Apple answers few
requests a day, so within the last 72 hours they are spread: first a screen whose app, title and address have no described screen within 10
minutes, then within 3 minutes, then the rest, chosen among up to 2,000 waiting screens. A screen with fewer than 8 words waits while others do.

## Reuse instead of sending

With a valid `index-gate` model on the Mac (see [ml/index-gate](../ml/index-gate/README.md)) and no mode stored, the gate is **on** while Apple
describes: a waiting screen that the model finds to say the same as a described one gets a copy of its description. It does this before a request,
and in a sweep that sends nothing, whenever background work is allowed (on power, or idle for 5 minutes), also when the day's requests are used
up. The sweep starts from the newest described screens and ends. Every copy is marked as Apple's. The AI page shows how many screens were sent and
reused today. The gate looks at text only and never judges terminals, Claude's desktop app or screens with fewer than 8 words.

## How much

**Apple's limit is your family's.** Cloud Pro in Shortcuts needs iCloud+ with 200 GB or more, and 2 TB has up to 5 times that. The higher limit is
shared by the Family Sharing members who share the plan, first come, first served; it can change with demand; and it resets around midnight,
normally in your time zone, with Family Sharing in that of whoever bought the plan ([Apple, 14 December 2026](https://support.apple.com/en-us/127901)).
Apple's terms let it restrict automated or excessive use ([terms](https://support.apple.com/en-us/148587)). On 30 December 2026, 30 answered
requests (141 pictures) in six minutes used up a day. Whether Apple counts requests or pictures is not known; a request has 5 pictures.

So skymac sends **at most 20 requests a day** (**At most a day**: 10, 20 or 30), days from local midnight, counted apart from OpenRouter's, at
least 10 s apart, one at a time, 60 s each. **Test** is not counted here, and neither is a request that got no answer.

When Apple says the limit is reached, skymac stops until 15 minutes after the next local midnight, however you choose afterwards: another service,
another shortcut, Restart Describing and Reset All do not lift it, a Test that works does. If the first request after that still meets the limit, it
waits 3 hours, at most twice, then until the next midnight. No screen loses a try. The limit is told by the command's words, "daily" and "limit",
in English; in another language, two errors in a row right after an answered request count as it. The words are not logged or stored.

After a request without an answer within 60 s it waits an hour, each time. After three other failures in a row it waits an hour, and after three such hours until the next day. A failed request costs no screen one of its
tries. After an answer with nothing usable in it, other screens are asked first and those of that request later one at a time; one that fails alone
is left until skymac restarts.

## Training

macOS's license does not let what Apple's model writes train another model. Its requests are marked in the history (`semantic_index_requests.arm`,
`apple-cloud`; `apple-cloud-copy` names the screens that got a copy), and `ml/index-gate` leaves all of them out. Anything new that exports
descriptions for training must do the same.

## Measured, and not

On 27 December 2026, on one Mac, with made-up screens only: `shortcuts run` took 5 pictures of 1200 x 760 and one prompt, answered in 3.4 and 5.1 s
with right JSON in the right order, worked while the Mac was locked, and showed no window or question. The same call as skymac makes it, by
identifier and into a file that is there already, answered in 4.9 s. At the limit the command exits with 1 and says "Error: Your family has reached
the daily limit for workflows and automations."

On 30 December 2026 it was measured whether the pictures themselves could tell more than the text does, on the same Mac, printing numbers only and
without any description by Apple (grey grids and Vision's feature print, validation and test weeks of `ml/index-gate`). Refusing a reuse because
the picture changed, measured on both, was no better than raising the text gate's threshold to refuse as many. Reusing where the gate never judges
(same window, near-identical picture and text) was measured on the validation weeks only, and in effect only for Claude's desktop app: at best 27
in 100 judged reuses were wrong, against 23 when the cloud is asked twice. Too few screens with few words could be judged to say anything,
Terminals have no labels, and how many of the waiting screens such a rule would answer was not measured. No picture is compared.

Not measured: how much the gate saves or gets wrong on Apple's descriptions, and what the sweep saves on current screens. The rules for when to
send and the limit have been run against stand-ins only.
