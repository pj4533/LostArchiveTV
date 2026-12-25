//
//  ThumbnailsContainer.swift
//  LostArchiveTV
//
//  Created by Claude on 4/25/25.
//

import SwiftUI

// Component for displaying video thumbnails in the timeline
struct ThumbnailsContainer: View {
    /// Pictures of the whole visible time window, in equal steps
    let thumbnails: [UIImage?]
    let thumbnailHeight: CGFloat
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(thumbnails.indices, id: \.self) { index in
                Color.gray.opacity(0.3)
                    .overlay {
                        if let image = thumbnails[index] {
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                    }
                    .clipped()
            }
        }
        .frame(height: thumbnailHeight)
    }
}
