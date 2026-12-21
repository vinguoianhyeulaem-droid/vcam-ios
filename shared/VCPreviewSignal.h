#pragma once
#import <Foundation/Foundation.h>
#include <notify.h>

// Public Darwin notification, carrying no image bytes or identifiers.
#define VC_PREVIEW_CHANGED_NOTIFICATION "com.example.vcamios.preview.changed"

static inline void VCPostPreviewChanged(void) {
    // Notification is an optimization; the preview client also polls asynchronously.
    uint32_t status = notify_post(VC_PREVIEW_CHANGED_NOTIFICATION);
    if (status != NOTIFY_STATUS_OK) {
        NSLog(@"[VCAM_IOS] preview notification failed status=%u", status);
    }
}
