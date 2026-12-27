//
//  ErrorView.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import SwiftUI

struct ErrorView: View {
    let error: String
    let onRetryTapped: () -> Void
    
    var body: some View {
        VStack(spacing: 20) {
            // Error icon
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 60))
                .foregroundColor(.red)
                .padding(.bottom, 10)
            
            // Error title
            Text("Something went wrong")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundColor(.white)
            
            // Error message
            Text(error)
                .font(.body)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            
            // Retry button
            Button(action: onRetryTapped) {
                HStack {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 18))
                    Text("Try Again")
                        .fontWeight(.medium)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .padding(.top, 10)
        }
        .padding()
    }
}

#Preview {
    ErrorView(error: "Failed to load video metadata") {}
        .preferredColorScheme(.dark)
        .background(Color.black)
}
