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

## How much

At most 200 requests a day (days end at midnight UTC), counted apart from OpenRouter's, at least 10 s apart, one at a time, 60 s each. After three
failures in a row it waits an hour, and after three such hours until the next day. A failed request costs no screen one of its tries. **Test** is not
in the 200. After an answer with nothing usable in it, other screens are asked first and those of that request later one at a time; one that fails
alone is left until skymac restarts.

## Training

macOS's license does not let what Apple's model writes train another model. Its requests are marked in the history (`semantic_index_requests.arm`,
`apple-cloud`; `apple-cloud-copy` names the screens that got a copy), and `ml/index-gate` leaves all of them out. Anything new that exports
descriptions for training must do the same.

## Measured, and not

On 27 December 2026, on one Mac, with made-up screens only: `shortcuts run` took 5 pictures of 1200 x 760 and one prompt, answered in 3.4 and 5.1 s
with right JSON in the right order, worked while the Mac was locked, and showed no window or question. Apple limits use per day without saying how
much (support.apple.com/en-us/148587), and what the command prints then is not known. The same call as skymac makes it, by identifier and into a file that is
there already, answered in 4.9 s. No real screen was tried, and skymac itself has only been run against a stand-in script.
