//
//  BaseView.swift
//  Tekken8 Frame Data
//
//  Created by 문영균 on 4/13/25.
//

import UIKit

// 의도적인 상속 기반 공통 View 클래스
// swiftlint:disable:next non_final_class
class BaseView: UIView {
    
    // MARK: Initializer
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        
        setupStyles()
        setupSubviews()
        setupSubviewLayouts()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        
        setupStyles()
        setupSubviews()
        setupSubviewLayouts()
    }
    
    // MARK: BaseView's lifecycle
    
    func setupStyles() {}
    
    func setupSubviews() {}
    
    func setupSubviewLayouts() {}
    
}
