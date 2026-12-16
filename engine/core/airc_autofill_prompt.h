// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#ifndef AIRC_CORE_AIRC_AUTOFILL_PROMPT_H_
#define AIRC_CORE_AIRC_AUTOFILL_PROMPT_H_

#import <Foundation/Foundation.h>

#include <memory>
#include "base/functional/callback_forward.h"

namespace autofill {
class AutofillBubbleBase;
class SaveAddressBubbleController;
class SaveCardBubbleController;
class UpdateAddressBubbleController;
}

namespace content {
class WebContents;
}

namespace airc {

autofill::AutofillBubbleBase* ShowSaveAddressPrompt(
    content::WebContents* contents,
    std::unique_ptr<autofill::SaveAddressBubbleController> controller);
autofill::AutofillBubbleBase* ShowUpdateAddressPrompt(
    content::WebContents* contents,
    std::unique_ptr<autofill::UpdateAddressBubbleController> controller);
autofill::AutofillBubbleBase* ShowSaveCardPrompt(
    content::WebContents* contents,
    autofill::SaveCardBubbleController* controller);
autofill::AutofillBubbleBase* SkipIbanBubble(content::WebContents* contents);
autofill::AutofillBubbleBase* SkipOfferNotification(content::WebContents* contents);
autofill::AutofillBubbleBase* SkipAddressSignInPromo(
    content::WebContents* contents, base::OnceClosure on_bubble_closed_callback);

// Inert stand-ins for upstream bubbles Airc does not draw. M160 controllers
// CHECK the bubble their DoShowBubble() gets back, so returning nullptr kills
// the browser (mandatory reauth after a saved-card fill did). Each returns a
// non-null bubble that closes itself on the next task as not-interacted: no
// accept/cancel/close callback runs, so no preference, opt-in or promo counter
// changes.
autofill::AutofillBubbleBase* SkipMandatoryReauthBubble(content::WebContents* contents);
autofill::AutofillBubbleBase* SkipAutofillAiBubble(content::WebContents* contents);
autofill::AutofillBubbleBase* SkipFilledCardInformationBubble(content::WebContents* contents);
autofill::AutofillBubbleBase* SkipVirtualCardEnrollBubble(content::WebContents* contents);

NSDictionary<NSString*, id>* AutofillPrompt(content::WebContents* contents);

void ResolveAutofillPrompt(content::WebContents* contents,
                           NSInteger prompt_id,
                           NSString* action);

}

#endif
