//
//  LoadingView.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import SwiftUI

struct LoadingView: View {
    @State private var isTurning = false
    
    var body: some View {
        ZStack {
            Color.black.opacity(0.85)
                .ignoresSafeArea()
            
            VStack(spacing: 30) {
                // Cool animated icon
                Image(systemName: "film.circle")
                    .font(.system(size: 80))
                    .foregroundColor(.white)
                    // Only the rotation. With `withAnimation`, whatever else changed at that moment was repeated for ever
                    // too: when it was the first layout of the home page, the page never came to rest.
                    .animation(.linear(duration: 2).repeatForever(autoreverses: false)) { icon in
                        icon.rotationEffect(.degrees(isTurning ? 360 : 0))
                    }
                    .onAppear { isTurning = true }
                
                // Simple text
                Text("Loading...")
                    .font(.headline)
                    .foregroundColor(.white)
            }
        }
    }
}

#Preview {
    LoadingView()
        .preferredColorScheme(.dark)
}