#pragma once
#import <Foundation/Foundation.h>
#include <notify.h>

// Public Darwin notification, carrying no image bytes or identifiers.
#define VC_PREVIEW_CHANGED_NOTIFICATION "com.example.vcamios.preview.changed"

// A timeout, a missing derivative or a failed render is not a switch-off.
typedef enum { VCPreviewKeep, VCPreviewReplace, VCPreviewClear } VCPreviewAction;
static inline VCPreviewAction VCPreviewActionForReply(NSDictionary *reply, BOOL rendered) {
    if ([reply[@"error"] isEqual:@"disabled-or-unselected"] ||
        [reply[@"error"] isEqual:@"capture-only"]) return VCPreviewClear;
    return rendered && [reply[@"available"] boolValue] ? VCPreviewReplace : VCPreviewKeep;
}

static inline void VCPostPreviewChanged(void) {
    // Notification is an optimization; the preview client also polls asynchronously.
    uint32_t status = notify_post(VC_PREVIEW_CHANGED_NOTIFICATION);
    if (status != NOTIFY_STATUS_OK) {
        NSLog(@"[VCAM_IOS] preview notification failed status=%u", status);
    }
}
