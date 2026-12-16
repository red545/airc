// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#include "airc/core/airc_browser_window.h"

#include "chrome/browser/ui/autofill/save_address_bubble_controller.h"
#include "chrome/browser/ui/autofill/update_address_bubble_controller.h"
#include "content/public/browser/web_contents.h"
#include "airc/core/airc_autofill_prompt.h"

namespace airc {

AircAutofillBubbleHandler::AircAutofillBubbleHandler() = default;
AircAutofillBubbleHandler::~AircAutofillBubbleHandler() = default;

// Only for bubbles whose M160 controllers handle a null bubble (omnibox
// autofill, churned users, wallet reminder). Controllers that CHECK the result
// get an inert Skip*() bubble instead (airc_autofill_prompt.h).
#define AIRC_NO_BUBBLE(...) \
  {                       \
    return nullptr;       \
  }
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::ShowSaveCreditCardBubble(
    content::WebContents* web_contents,
    autofill::SaveCardBubbleController* controller,
    bool) {
  return ShowSaveCardPrompt(web_contents, controller);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::ShowIbanBubble(
    content::WebContents* web_contents,
    autofill::IbanBubbleController*,
    bool,
    autofill::IbanBubbleType) {
  return SkipIbanBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowOfferNotificationBubble(content::WebContents* web_contents,
                                autofill::OfferNotificationBubbleController*,
                                bool) {
  return SkipOfferNotification(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowSaveAutofillAiDataBubble(content::WebContents* web_contents,
                                 autofill::AutofillAiImportDataController*) {
  return SkipAutofillAiBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowAutofillAiLocalSaveNotification(
        content::WebContents* web_contents,
        autofill::AutofillAiImportDataController*) {
  return SkipAutofillAiBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowSaveAddressProfileBubble(
        content::WebContents* web_contents,
        std::unique_ptr<autofill::SaveAddressBubbleController> controller,
        bool) {
  return ShowSaveAddressPrompt(web_contents, std::move(controller));
}
#if BUILDFLAG(ENABLE_DICE_SUPPORT)
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::ShowAddressSignInPromo(
    content::WebContents* web_contents,
    const autofill::AutofillProfile&, base::OnceClosure on_bubble_closed_callback) {
  return SkipAddressSignInPromo(web_contents, std::move(on_bubble_closed_callback));
}
#endif
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowUpdateAddressProfileBubble(
        content::WebContents* web_contents,
        std::unique_ptr<autofill::UpdateAddressBubbleController> controller,
        bool) {
  return ShowUpdateAddressPrompt(web_contents, std::move(controller));
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowFilledCardInformationBubble(
        content::WebContents* web_contents,
        autofill::FilledCardInformationBubbleController*,
        bool) {
  return SkipFilledCardInformationBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowVirtualCardEnrollBubble(content::WebContents* web_contents,
                                autofill::VirtualCardEnrollBubbleController*,
                                bool) {
  return SkipVirtualCardEnrollBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowVirtualCardEnrollConfirmationBubble(
        content::WebContents* web_contents,
        autofill::VirtualCardEnrollBubbleController*) {
  return SkipVirtualCardEnrollBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowMandatoryReauthBubble(content::WebContents* web_contents,
                              autofill::MandatoryReauthBubbleController*,
                              bool,
                              autofill::MandatoryReauthBubbleType) {
  return SkipMandatoryReauthBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowSaveCardConfirmationBubble(
        content::WebContents* web_contents,
        autofill::SaveCardBubbleController* controller) {
  return ShowSaveCardPrompt(web_contents, controller);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowSaveIbanConfirmationBubble(content::WebContents* web_contents,
                                   autofill::IbanBubbleController*) {
  return SkipIbanBubble(web_contents);
}
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowOmniboxAutofillBubble(content::WebContents*,
                              autofill::OmniboxAutofillBubbleController*)
        AIRC_NO_BUBBLE()
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowPaymentsChurnedUsersBubble(
        content::WebContents*,
        autofill::PaymentsChurnedUsersBubbleController*,
        bool) AIRC_NO_BUBBLE()
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowPaymentsChurnedUsersConfirmationBubble(
        content::WebContents*,
        autofill::PaymentsChurnedUsersBubbleController*) AIRC_NO_BUBBLE()
autofill::AutofillBubbleBase* AircAutofillBubbleHandler::
    ShowWalletReminderNoticeBubble(
        content::WebContents*,
        autofill::WalletReminderNoticeBubbleController*,
        bool) AIRC_NO_BUBBLE()
#undef AIRC_NO_BUBBLE

}
