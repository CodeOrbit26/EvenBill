"""
Clarification & Draft Confirmation Prompt Generator for EvenBill Voice Phase 2.
Generates short, natural clarification questions in English, Hindi, or Hinglish
from validated draft gaps, ambiguities, and split contradictions.
"""

from typing import Optional, Tuple

from app.schemas.voice_draft import VoiceExpenseDraft


def _wants_hindi_or_hinglish(preferred_language: str) -> str:
    lang = (preferred_language or "auto").strip().lower()
    if lang == "hi":
        return "hi"
    if lang == "hinglish":
        return "hinglish"
    if lang == "en":
        return "en"
    return "en"


def build_clarification_or_summary(
    *,
    draft: VoiceExpenseDraft,
    preferred_language: str,
    everyone_needs_group: bool = False,
) -> Tuple[Optional[str], str]:
    """
    Produces (clarification_question, assistant_speech) strictly from validated draft state.
    Never invents figures, participants, or ledger confirmations.
    """
    tone = _wants_hindi_or_hinglish(preferred_language)

    if draft.status == "CANCELLED":
        if tone == "hi":
            return None, "ठीक है, यह एक्सपेंस ड्राफ्ट रद्द कर दिया गया है।"
        if tone == "hinglish":
            return None, "Theek hai, yeh expense draft cancel kar diya hai. Kuch save nahi hua."
        return None, "Okay, I canceled this expense draft. Nothing was saved."

    # 1. Surface contradictions or mathematical split/payer errors first
    if draft.validation_errors:
        msg = draft.validation_errors[0]
        return msg, msg

    # 2. Ambiguous contacts/groups — ask before choosing
    if draft.ambiguities:
        amb = draft.ambiguities[0]
        names = [c.display_name for c in amb.candidates]
        joined = (
            f"{', '.join(names[:-1])} or {names[-1]}"
            if len(names) > 1
            else names[0]
        )
        if amb.role == "group":
            q = (
                f"Kai groups '{amb.mention}' se match karte hain: {joined}. Kaunsa group select karun?"
                if tone == "hinglish"
                else f"Multiple groups match '{amb.mention}': {joined}. Which group did you mean?"
            )
            return q, q
        q = (
            f"'{amb.mention}' naam se kai log mile: {joined}. Aap kiski baat kar rahe hain?"
            if tone == "hinglish"
            else f"Multiple people match '{amb.mention}': {joined}. Which one did you mean?"
        )
        return q, q

    # 3. Unresolved names/groups (never auto-created)
    if draft.unresolved_mentions:
        missing_name = draft.unresolved_mentions[0]
        q = (
            f"Mujhe '{missing_name}' aapke EvenBill contacts ya groups mein nahi mila. Kripya sahi naam ya group batayein."
            if tone == "hinglish"
            else f"I couldn't find '{missing_name}' in your EvenBill groups or contacts. Please name an existing contact or group."
        )
        return q, q

    # 4. 'Everyone' / 'sabke beech' requested without resolved group
    if everyone_needs_group:
        q = (
            "Sabke beech split karne ke liye kaunsa group use karna hai?"
            if tone == "hinglish"
            else "Which group's members should I split this expense across?"
        )
        return q, q

    # 5. Missing core fields — combine concise single-turn questions
    missing = set(draft.missing_fields)
    if missing:
        parts = []
        if "amount" in missing:
            parts.append("total amount" if tone == "en" else "amount")
        if "description" in missing:
            parts.append("what it was for" if tone == "en" else "kis cheez ka expense hai")
        if "payer" in missing:
            parts.append("who paid" if tone == "en" else "payment kisne kiya")
        if "participants" in missing:
            parts.append(
                "who should share the expense"
                if tone == "en"
                else "expense kiske beech split hoga"
            )
        if "split_allocations" in missing:
            parts.append(
                f"the exact {draft.split_method.lower()} breakdown"
                if tone == "en"
                else f"har member ka {draft.split_method.lower()} breakdown"
            )

        if "payer" in missing and "participants" in missing and "amount" not in missing:
            item_label = draft.description or "expense"
            q = (
                f"{item_label} ke liye payment kisne kiya, aur yeh kiske beech split hoga?"
                if tone == "hinglish"
                else f"Who paid for the {item_label.lower()}, and who should share the expense?"
            )
            return q, q

        if missing == {"participants"} and draft.amount is not None:
            amt_str = f"{draft.amount} {draft.currency}"
            desc_label = draft.description or "expense"
            q = (
                f"Yeh {amt_str} ka {desc_label} kis-kis ke beech split karna hai?"
                if tone == "hinglish"
                else f"Who shared this {amt_str} {desc_label.lower()} with you?"
            )
            return q, q

        if missing == {"payer"} and draft.description:
            desc_label = draft.description.lower()
            if draft.participants and len(draft.participants) >= 2 and not draft.split_method_explicit:
                names = " and ".join(p.name for p in draft.participants) if len(draft.participants) == 2 else f"all {len(draft.participants)} people"
                q = (
                    f"{draft.description} ka payment kisne kiya, aur kya {names} mein equally split karun?"
                    if tone == "hinglish"
                    else f"Who paid for {desc_label}, and should I split it equally between {names}?"
                )
                return q, q

        if len(parts) == 1:
            detail = parts[0]
        else:
            detail = f"{', '.join(parts[:-1])}, and {parts[-1]}"

        if tone == "hinglish":
            q = f"Draft complete karne ke liye {detail} batayein."
        elif tone == "hi":
            q = f"ड्राफ्ट पूरा करने के लिए कृपया {detail} बताएं।"
        else:
            q = f"Could you share {detail} so I can complete the draft?"
        return q, q

    # 6. Draft is complete and ready for user review on screen (never auto-committed)
    amt_str = f"{draft.amount} {draft.currency}" if draft.amount is not None else draft.currency
    desc_str = draft.description or "Expense"
    payer_str = ", ".join(p.name for p in draft.payers) if draft.payers else "You"
    part_count = len(draft.participants)
    method_label = draft.split_method.lower()

    if tone == "hinglish":
        summary = (
            f"Draft ready hai (save nahi hua): {amt_str} ka {desc_str}, paid by {payer_str}, "
            f"{part_count} logon mein {method_label} split. Review kar lijiye."
        )
    elif tone == "hi":
        summary = (
            f"ड्राफ्ट समीक्षा के लिए तैयार है (अभी सेव नहीं हुआ): {amt_str} ({desc_str}), "
            f"{part_count} लोगों में {method_label} विभाजन।"
        )
    else:
        summary = (
            f"Draft ready for your review (not saved yet): {amt_str} for {desc_str}, "
            f"paid by {payer_str}, split {method_label} across {part_count} people."
        )
    return None, summary
