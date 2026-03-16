"""Teams bot that uses AI Foundry Agent SDK for conversation logic.

Bot Framework handles Teams-specific concerns (file attachments, channel auth).
All AI logic is delegated to the AI Foundry Agent via agent_helper.py.

Conversation flow:
1. User sends a message → forwarded to the AI Foundry Agent
2. User uploads a video → bot downloads it, notifies agent, agent asks for product name
3. User provides product name → agent calls upload_video tool → bot executes upload
4. Agent confirms upload to user
"""

import logging
import aiohttp
from botbuilder.core import ActivityHandler, TurnContext, MessageFactory
from botbuilder.schema import Activity, ActivityTypes, Attachment

from agent_helper import AgentHelper
from video_validator import validate_video, SUPPORTED_EXTENSIONS, SUPPORTED_VIDEO_CODECS

logger = logging.getLogger(__name__)


# Human-readable codec names for user-facing messages
_CODEC_DISPLAY_NAMES = {
    "avc1": "H.264", "avc3": "H.264",
    "hev1": "H.265/HEVC", "hvc1": "H.265/HEVC",
    "mp4v": "MPEG-4",
    "vp08": "VP8", "vp09": "VP9",
    "mp1v": "MPEG-1", "mp2v": "MPEG-2",
}


def _format_accepted_info() -> str:
    """Build a user-friendly string listing accepted file types and codecs."""
    extensions = ", ".join(f".{e}" for e in sorted(SUPPORTED_EXTENSIONS))
    codec_names = sorted(set(_CODEC_DISPLAY_NAMES.values()))
    codecs = ", ".join(codec_names)
    return (
        f"**Accepted file types:** {extensions}\n\n"
        f"**Accepted video codecs:** {codecs}"
    )


class ProcedureBot(ActivityHandler):
    """Bot that delegates conversation logic to AI Foundry Agent."""

    def __init__(self, agent_helper: AgentHelper):
        self._agent_helper = agent_helper

    async def on_message_activity(self, turn_context: TurnContext):
        conversation_id = turn_context.activity.conversation.id
        activity = turn_context.activity
        user_text = activity.text or ""

        logger.info(
            "on_message_activity: text=%s, attachments=%d, conversation=%s",
            user_text[:100],
            len(activity.attachments) if activity.attachments else 0,
            conversation_id[:50],
        )

        # Check for video file attachments
        attachments = activity.attachments or []
        video_attachment, rejected_file = self._find_video_attachment(attachments)

        if rejected_file:
            await turn_context.send_activity(
                MessageFactory.text(
                    f"**Unsupported file type:** `{rejected_file}`\n\n"
                    f"I can only process video files.\n\n"
                    f"{_format_accepted_info()}"
                )
            )
            return

        video_bytes = None
        video_filename = None

        if video_attachment:
            logger.info(
                "Found video attachment: contentType=%s, name=%s",
                video_attachment.content_type,
                video_attachment.name,
            )
            # Download the video file
            video_bytes, video_filename = await self._download_attachment(
                turn_context, video_attachment
            )
            if video_bytes is None:
                return  # Error already sent to user

            # Validate video format before proceeding
            validation = validate_video(video_filename, video_bytes)
            if not validation.valid:
                logger.warning(
                    "Video rejected: file=%s, codec=%s",
                    video_filename,
                    validation.codec,
                )
                await turn_context.send_activity(
                    MessageFactory.text(validation.message)
                )
                return

            if not user_text:
                user_text = "I've uploaded a video file."

        # Send typing indicator
        await turn_context.send_activity(Activity(type=ActivityTypes.typing))

        # Delegate to the AI Foundry Agent
        try:
            response = await self._agent_helper.process_message(
                conversation_id=conversation_id,
                user_text=user_text,
                video_bytes=video_bytes,
                video_filename=video_filename,
            )
            await turn_context.send_activity(MessageFactory.text(response))
        except Exception as e:
            logger.exception("Error processing message through agent")
            await turn_context.send_activity(
                MessageFactory.text(
                    "Sorry, something went wrong. Please try again."
                )
            )

    async def on_members_added_activity(self, members_added, turn_context: TurnContext):
        for member in members_added:
            if member.id != turn_context.activity.recipient.id:
                # Let the agent generate a welcome message
                try:
                    response = await self._agent_helper.process_message(
                        conversation_id=turn_context.activity.conversation.id,
                        user_text="[System: A new user has joined the conversation. Please welcome them and explain what you can do.]",
                    )
                    await turn_context.send_activity(MessageFactory.text(response))
                except Exception:
                    logger.exception("Error generating welcome message")
                    await turn_context.send_activity(
                        MessageFactory.text(
                            "Welcome to **Procedure Generation**!\n\n"
                            "I can help you create step-by-step work instructions from a video.\n\n"
                            "To get started, **upload a video file** of your product being built.\n\n"
                            f"{_format_accepted_info()}"
                        )
                    )

    async def on_invoke_activity(self, turn_context: TurnContext):
        """Handle invoke activities (file consent, messaging extensions, etc.)."""
        activity = turn_context.activity
        logger.info(
            "on_invoke_activity: name=%s, value=%s",
            activity.name,
            str(activity.value)[:500] if activity.value else "None",
        )
        return await super().on_invoke_activity(turn_context)

    async def on_unrecognized_activity_type(self, turn_context: TurnContext):
        """Catch-all for any activity type we don't explicitly handle."""
        activity = turn_context.activity
        logger.warning(
            "Unrecognized activity: type=%s, name=%s",
            activity.type,
            activity.name or "",
        )

    def _find_video_attachment(
        self, attachments: list[Attachment]
    ) -> tuple[Attachment | None, str | None]:
        """Find the first uploadable video attachment in the message.

        Teams file uploads arrive as application/vnd.microsoft.teams.file.download.info.
        Bot Framework Emulator / other channels may use video/* or application/octet-stream.

        Returns:
            (attachment, None) if a valid video attachment is found.
            (None, filename) if a non-video file was uploaded (rejected).
            (None, None) if no file attachments at all.
        """
        SKIP_TYPES = {
            "text/html",
            "application/vnd.microsoft.card.adaptive",
            "application/vnd.microsoft.card.hero",
            "application/vnd.microsoft.card.thumbnail",
        }
        rejected_file = None
        for attachment in attachments:
            ct = attachment.content_type or ""
            logger.info(
                "  Checking attachment: contentType=%s, name=%s",
                ct,
                attachment.name,
            )
            if ct in SKIP_TYPES:
                continue
            if ct == "application/vnd.microsoft.teams.file.download.info":
                # Early extension check — reject non-video files before download
                name = attachment.name or ""
                ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
                if ext and ext not in SUPPORTED_EXTENSIONS:
                    rejected_file = name
                    continue
                return attachment, None
            if ct.startswith("video/"):
                return attachment, None
            if ct.startswith("application/") and attachment.content_url:
                return attachment, None
        return None, rejected_file

    async def _download_attachment(
        self,
        turn_context: TurnContext,
        attachment: Attachment,
    ) -> tuple[bytes | None, str | None]:
        """Download a file attachment and return (bytes, filename).

        Returns (None, None) if download fails (error sent to user).
        """
        try:
            if attachment.content_type == "application/vnd.microsoft.teams.file.download.info":
                download_url = attachment.content.get("downloadUrl", "")
                filename = attachment.name or "video.mp4"
            else:
                download_url = attachment.content_url
                filename = attachment.name or "video.mp4"

            if not download_url:
                await turn_context.send_activity(
                    MessageFactory.text(
                        "I couldn't find a download URL for that file. "
                        "Please try uploading the video again."
                    )
                )
                return None, None

            async with aiohttp.ClientSession() as session:
                async with session.get(download_url) as response:
                    if response.status != 200:
                        await turn_context.send_activity(
                            MessageFactory.text(
                                f"Failed to download the video (HTTP {response.status}). "
                                "Please try again."
                            )
                        )
                        return None, None
                    video_bytes = await response.read()

            return video_bytes, filename

        except Exception as e:
            logger.exception("Error downloading attachment")
            await turn_context.send_activity(
                MessageFactory.text(
                    f"An error occurred while downloading the video: {str(e)}\n\n"
                    "Please try uploading again."
                )
            )
            return None, None
