"""What the model is asked about a screen."""

ACTIVITIES = {
    "coding": "writing or running code, terminals, logs, git, developer tools and dashboards",
    "ai_chat": "a conversation with an AI assistant",
    "reading": "reading an article, paper, documentation or long page",
    "searching": "search results, or looking for something",
    "writing": "writing a document, note or slides",
    "messaging": "chat, text messages or calls with people",
    "email": "an email inbox, or reading or writing an email",
    "media": "video, music, photos, games or social feeds",
    "shopping": "shops, products, orders, deliveries or travel booking",
    "admin": "accounts, forms, banking, bills, calendars or official matters",
    "system": "settings, files, installing apps, the desktop, or nothing in particular",
    "creating": "design, data analysis, spreadsheets, science or other specialist tools",
}
NAMES = list(ACTIVITIES)

# How sure the model has to be before skymac believes an activity. The others are always "unsure": on 589 screens
# labelled by Claude it found 16% of the media screens and 23% of the writing, and it mixes up reading and coding.
BELIEVED = {"messaging": 0.5, "email": 0.5, "ai_chat": 0.5, "admin": 0.5, "coding": 0.75, "system": 0.75}

SAME_TASK = "Is the person still doing the same task as on the previous screen?"
SENSITIVE = (
    "Does the screen show something private that should not be kept: a password, key or code, payment or bank details, "
    "an identity number, health details, or a personal conversation?"
)
